import Foundation
import XCTest
@testable import Orbit

// Test-target only. Per-host fixtures avoid replacing process-global
// URLProtocol handlers or accidentally reaching a real TV. Unmatched
// requests fail closed. Inspired by URLProtocol-based test harnesses.
private final class TVHTTPFixtureProtocol: URLProtocol, @unchecked Sendable {
    struct Fixture: Sendable {
        var status = 200
        var body = Data()
        var error: URLError.Code?
        var delay: TimeInterval = 0
    }

    private final class Registry: @unchecked Sendable {
        let lock = NSLock()
        var routes: [String: Fixture] = [:]
        var requests: [String: [URLRequest]] = [:]

        func install(_ fixture: Fixture, for host: String) {
            lock.lock(); defer { lock.unlock() }
            routes[host] = fixture
            requests[host] = []
        }

        func take(_ request: URLRequest) -> Fixture? {
            lock.lock(); defer { lock.unlock() }
            guard let host = request.url?.host, let fixture = routes[host] else { return nil }
            requests[host, default: []].append(request)
            return fixture
        }

        func recorded(for host: String) -> [URLRequest] {
            lock.lock(); defer { lock.unlock() }
            return requests[host] ?? []
        }

        func remove(_ host: String) {
            lock.lock(); defer { lock.unlock() }
            routes.removeValue(forKey: host)
            requests.removeValue(forKey: host)
        }
    }

    private static let registry = Registry()
    private let stateLock = NSRecursiveLock()
    private var stopped = false

    static func install(_ fixture: Fixture, host: String) {
        registry.install(fixture, for: host)
    }
    static func requests(host: String) -> [URLRequest] { registry.recorded(for: host) }
    static func remove(host: String) { registry.remove(host) }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let fixture = Self.registry.take(request) else {
            client?.urlProtocol(self, didFailWithError: URLError(.resourceUnavailable))
            return
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + fixture.delay) { [weak self] in
            self?.deliver(fixture)
        }
    }

    private func deliver(_ fixture: Fixture) {
        stateLock.lock(); defer { stateLock.unlock() }
        guard !stopped else { return }
        if let error = fixture.error {
            client?.urlProtocol(self, didFailWithError: URLError(error))
            return
        }
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: fixture.status,
                                             httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !stopped { client?.urlProtocol(self, didLoad: fixture.body) }
        if !stopped { client?.urlProtocolDidFinishLoading(self) }
    }

    override func stopLoading() {
        stateLock.lock(); defer { stateLock.unlock() }
        stopped = true
    }
}

final class SamsungHTTPFixtureTests: XCTestCase {
    @MainActor
    private func withFixture(
        host: String, fixture: TVHTTPFixtureProtocol.Fixture,
        expectedIdentity: String? = nil,
        run: (SamsungTizenAdapter) async throws -> Void
    ) async rethrows {
        TVHTTPFixtureProtocol.install(fixture, host: host)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [TVHTTPFixtureProtocol.self]
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration)
        defer {
            session.invalidateAndCancel()
            TVHTTPFixtureProtocol.remove(host: host)
        }
        let adapter = SamsungTizenAdapter(
            device: TVDevice(id: expectedIdentity ?? "samsung-\(host)", name: "Fixture", platform: .samsung, host: host),
            expectedIdentity: expectedIdentity, restSession: session)
        try await run(adapter)
    }

    private func metadata(id: String) -> Data {
        Data("""
        {"device":{"OS":"Tizen","id":"\(id)","name":"Fixture%20TV","wifiMac":"02:11:22:33:44:55"}}
        """.utf8)
    }

    @MainActor
    func testRealIdentifyUsesUnauthenticatedMetadataAndNormalizesIdentity() async throws {
        let host = "127.0.0.11"
        try await withFixture(host: host, fixture: .init(body: metadata(id: "Fixture-TV-A"))) { adapter in
            let identified = try await adapter.identify()
            XCTAssertEqual(identified.id, "samsung-fixture-tv-a")
            XCTAssertEqual(identified.name, "Fixture TV")
            XCTAssertEqual(identified.macAddresses, ["02:11:22:33:44:55"])
            let requests = TVHTTPFixtureProtocol.requests(host: host)
            XCTAssertEqual(requests.count, 1)
            XCTAssertEqual(requests.first?.url?.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")), "api/v2")
            XCTAssertNil(requests.first?.value(forHTTPHeaderField: "Authorization"))
            XCTAssertNil(requests.first?.url?.query)
        }
    }

    @MainActor
    func testRecycledAddressRejectedBeforeRemoteSession() async throws {
        let host = "127.0.0.12"
        await withFixture(host: host, fixture: .init(body: metadata(id: "Fixture-TV-B")),
                          expectedIdentity: "samsung-fixture-tv-a") { adapter in
            do {
                _ = try await adapter.connect()
                XCTFail("A recycled address must not reach the remote handshake.")
            } catch let error as TVControlError {
                guard case .transport = error else { return XCTFail("Expected identity mismatch") }
                XCTAssertEqual(adapter.device.id, "samsung-fixture-tv-a")
            } catch { XCTFail("Unexpected error: \(error)") }
            XCTAssertEqual(TVHTTPFixtureProtocol.requests(host: host).count, 1)
        }
    }

    @MainActor
    func testHTTP401And403AreRejectedNotIdentityOrTokenRevocation() async {
        for status in [401, 403] {
            await withFixture(host: "127.0.0.\(status == 401 ? 13 : 14)", fixture: .init(status: status, body: metadata(id: "Fixture"))) { adapter in
                do { _ = try await adapter.identify(); XCTFail("Expected rejected metadata") }
                catch let error as TVControlError {
                    guard case .rejected(let actual, _) = error else { return XCTFail("Expected HTTP rejection") }
                    XCTAssertEqual(actual, status)
                } catch { XCTFail("Unexpected error") }
            }
        }
    }

    @MainActor
    func testMalformedMetadataDoesNotBecomeNetworkOutage() async {
        for (index, data) in [
            Data("not JSON".utf8),
            Data(#"{"device":{"OS":"Tizen","id":"   "}}"#.utf8),
            Data(#"{"device":{"OS":"Other","id":"Fixture"}}"#.utf8)
        ].enumerated() {
            await withFixture(host: "127.0.0.\(20 + index)", fixture: .init(body: data)) { adapter in
                do { _ = try await adapter.identify(); XCTFail("Expected invalid identity") }
                catch let error as TVControlError {
                    guard case .invalidResponse = error else { return XCTFail("Expected invalid response") }
                } catch { XCTFail("Unexpected error") }
            }
        }
    }

    @MainActor
    func testTransportTimeoutRemainsReachabilityFailure() async {
        await withFixture(host: "127.0.0.30", fixture: .init(error: .timedOut)) { adapter in
            do { _ = try await adapter.identify(); XCTFail("Expected timeout") }
            catch let error as TVControlError {
                guard case .unreachable = error else { return XCTFail("Expected unreachable") }
            } catch { XCTFail("Unexpected error") }
        }
    }

    @MainActor
    func testCancelledDelayedResponseDoesNotBecomeOfflineError() async {
        await withFixture(host: "127.0.0.31", fixture: .init(body: metadata(id: "Late"), delay: 0.8)) { adapter in
            let task = Task { try await adapter.identify() }
            try? await Task.sleep(for: .milliseconds(50))
            task.cancel()
            do { _ = try await task.value; XCTFail("Expected cancellation") }
            catch is CancellationError {}
            catch { XCTFail("Expected cancellation, got \(error)") }
        }
    }
}

final class LGRegistrationFixtureTests: XCTestCase {
    func testUnrelatedResponseCannotCompletePairingOrRevokeCredential() {
        XCTAssertEqual(LGRegistrationEvent.parse([
            "id": "orbit_live_1", "type": "error", "error": "401 insufficient permissions"
        ]), .ignore)
        XCTAssertEqual(LGRegistrationEvent.parse([
            "id": "other", "type": "registered", "payload": ["client-key": "fixture"]
        ]), .ignore)
    }

    func testPromptPINAndRegistrationRemainDistinct() {
        for (kind, expected) in [("PROMPT", LGRegistrationEvent.prompt), ("PIN", .pin)] {
            XCTAssertEqual(LGRegistrationEvent.parse([
                "id": "register_0", "type": "response", "payload": ["pairingType": kind]
            ]), expected)
        }
        XCTAssertEqual(LGRegistrationEvent.parse([
            "id": "register_0", "type": "registered", "payload": ["client-key": "fixture"]
        ]), .registered("fixture"))
        XCTAssertEqual(LGRegistrationEvent.parse([
            "id": "register_0", "type": "registered", "payload": ["client-key": ""]
        ]), .denied(authorizationFailure: false))
    }

    func testExplicitDenialAndAuthenticationFailureAreDistinguished() {
        XCTAssertEqual(LGRegistrationEvent.parse([
            "id": "register_0", "type": "response", "payload": ["returnValue": false]
        ]), .denied(authorizationFailure: false))
        XCTAssertEqual(LGRegistrationEvent.parse([
            "id": "register_0", "type": "error", "error": "403 unauthorized"
        ]), .denied(authorizationFailure: true))
    }
}

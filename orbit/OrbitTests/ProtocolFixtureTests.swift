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
        var routes: [String: [Fixture]] = [:]
        var requests: [String: [URLRequest]] = [:]

        func install(_ fixtures: [Fixture], for host: String) {
            lock.lock(); defer { lock.unlock() }
            routes[host] = fixtures
            requests[host] = []
        }

        func take(_ request: URLRequest) -> Fixture? {
            lock.lock(); defer { lock.unlock() }
            guard let host = request.url?.host, let queued = routes[host] else { return nil }
            requests[host, default: []].append(request)
            guard let fixture = queued.first else { return nil }
            routes[host] = Array(queued.dropFirst())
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
        registry.install([fixture], for: host)
    }
    static func install(_ fixtures: [Fixture], host: String) { registry.install(fixtures, for: host) }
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

#if DEBUG
final class PhilipsJointSpaceV1FixtureTests: XCTestCase {
    private func system(serial: String = "TESTSERIAL-A", version: Int? = nil) -> Data {
        var json: [String: Any] = [
            "serialnumber": serial, "model": "55PFL6007T/12",
            "name": "Fixture Philips", "softwareversion": "synthetic-fw"
        ]
        if let version { json["api_version"] = ["Major": version] }
        return try! JSONSerialization.data(withJSONObject: json)
    }

    private var sources: Data { Data(#"{"hdmi1":{"name":"HDMI 1"},"hdmi2":{"name":"HDMI 2"}}"#.utf8) }

    @MainActor
    private func withAdapter(
        host: String, fixtures: [TVHTTPFixtureProtocol.Fixture],
        expected: String? = nil,
        run: (PhilipsJointSpaceV1Adapter) async throws -> Void
    ) async rethrows {
        TVHTTPFixtureProtocol.install(fixtures, host: host)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [TVHTTPFixtureProtocol.self]
        config.urlCache = nil
        let session = URLSession(configuration: config)
        defer {
            session.invalidateAndCancel()
            TVHTTPFixtureProtocol.remove(host: host)
        }
        let adapter = PhilipsJointSpaceV1Adapter(
            device: TVDevice(id: expected ?? "philips-\(host)", name: "Fixture", platform: .philips, host: host, port: 1925),
            expectedIdentity: expected, session: session)
        try await run(adapter)
    }

    func testClearSerialIsCanonicalAcrossAddressesAndVersionOne() throws {
        let identity = try JointSpaceV1Identity.parse(system())
        let same = try JointSpaceV1Identity.parse(system(serial: "testserial-a", version: 1))
        XCTAssertEqual(identity.id, same.id)
        XCTAssertEqual(identity.id.count, 72)
        XCTAssertEqual(TVReconnectIdentity.expectedID(for:
            TVDevice(id: identity.id, name: identity.name, platform: .philips, host: "192.168.77.10")), identity.id)
        XCTAssertNil(TVReconnectIdentity.expectedID(for:
            TVDevice(id: "philips-192.168.77.10", name: "Fixture", platform: .philips, host: "192.168.77.10")))
    }

    func testV6EncryptedIdentityAndOtherPortalsAreRejected() throws {
        XCTAssertThrowsError(try JointSpaceV1Identity.parse(system(version: 6)))
        XCTAssertThrowsError(try JointSpaceV1Identity.parse(Data(#"{"serialnumber_encrypted":"synthetic","model_encrypted":"synthetic","softwareversion":"x"}"#.utf8)))
        XCTAssertThrowsError(try JointSpaceV1Identity.parse(Data(#"{"serialnumber":"TESTSERIAL-A","model":"Vestel-TV","softwareversion":"x"}"#.utf8)))
        XCTAssertThrowsError(try JointSpaceV1Identity.parse(system(serial: "00000000")))
    }

    func testWriteAcknowledgmentsDoNotAcceptPortalErrorPages() throws {
        try JointSpaceV1Wire.validateAcknowledgement(Data("Ok".utf8))
        try JointSpaceV1Wire.validateAcknowledgement(Data("{}".utf8))
        XCTAssertThrowsError(try JointSpaceV1Wire.validateAcknowledgement(Data("<html>Login</html>".utf8)))
        XCTAssertThrowsError(try JointSpaceV1Wire.validateAcknowledgement(Data(#"{"error":"not authorized"}"#.utf8)))
        XCTAssertThrowsError(try JointSpaceV1Wire.validateAcknowledgement(Data()))
    }

    @MainActor
    func testRealAdapterRechecksIdentityAndSendsOnlyPublicV1Key() async throws {
        let host = "192.168.77.11"
        try await withAdapter(host: host, fixtures: [
            .init(body: system()), .init(body: sources), .init(body: system()), .init(body: Data("Ok".utf8))
        ]) { adapter in
            let connection = try await adapter.connect()
            XCTAssertTrue(connection.capabilities.contains(.inputSelection))
            XCTAssertFalse(connection.capabilities.contains(.appLaunching))
            try await adapter.send(.up)
            let requests = TVHTTPFixtureProtocol.requests(host: host)
            XCTAssertEqual(requests.map { $0.url?.path }, ["/1/system", "/1/sources", "/1/system", "/1/input/key"])
            XCTAssertEqual(requests.map { $0.httpMethod }, ["GET", "GET", "GET", "POST"])
            XCTAssertTrue(requests.allSatisfy { $0.url?.scheme == "http" && $0.url?.port == 1925 && $0.value(forHTTPHeaderField: "Authorization") == nil })
        }
    }

    @MainActor
    func testRecycledAddressNeverReceivesMutation() async throws {
        let host = "192.168.77.12"
        try await withAdapter(host: host, fixtures: [
            .init(body: system()), .init(body: sources), .init(body: system(serial: "TESTSERIAL-B"))
        ]) { adapter in
            _ = try await adapter.connect()
            do { try await adapter.send(.power); XCTFail("Wrong TV should not receive a command") }
            catch let error as TVControlError {
                guard case .transport = error else { return XCTFail("Expected identity mismatch") }
            }
            let requests = TVHTTPFixtureProtocol.requests(host: host)
            XCTAssertEqual(requests.count, 3)
            XCTAssertTrue(requests.allSatisfy { $0.httpMethod == "GET" })
        }
    }

    @MainActor
    func testDeniedOptionalSourcesDoNotBlockEssentialRemote() async throws {
        let host = "192.168.77.13"
        try await withAdapter(host: host, fixtures: [
            .init(body: system()), .init(status: 403)
        ]) { adapter in
            let connection = try await adapter.connect()
            XCTAssertEqual(connection.state, .connected)
            XCTAssertFalse(connection.capabilities.contains(.inputSelection))
        }
    }

    @MainActor
    func testOnlyAdvertisedSourceIDsCanBeSelected() async throws {
        let host = "192.168.77.14"
        try await withAdapter(host: host, fixtures: [
            .init(body: system()), .init(body: sources), .init(body: system()), .init(body: sources)
        ]) { adapter in
            _ = try await adapter.connect()
            do {
                try await adapter.select(input: TVInput(id: "arbitrary", name: "Unknown"))
                XCTFail("Unadvertised input was accepted")
            } catch let error as TVControlError {
                guard case .unsupported = error else { return XCTFail("Expected unsupported") }
            }
            XCTAssertEqual(TVHTTPFixtureProtocol.requests(host: host).count, 4)
            XCTAssertFalse(TVHTTPFixtureProtocol.requests(host: host).contains { $0.httpMethod == "POST" })
        }
    }
}
#endif

#if DEBUG
@MainActor
final class SonySupplementFixtureTests: XCTestCase {
    private func withClient(host: String, fixtures: [TVHTTPFixtureProtocol.Fixture],
                            ownsSession: @escaping @MainActor () -> Bool = { true },
                            run: (SonyBraviaSupplement) async throws -> Void) async throws {
        TVHTTPFixtureProtocol.install(fixtures, host: host)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [TVHTTPFixtureProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel(); TVHTTPFixtureProtocol.remove(host: host) }
        let device = TVDevice(id: "androidtv-0123456789abcdef0123456789abcdef",
                              name: "TV", platform: .androidTV, host: host)
        let client = try XCTUnwrap(SonyBraviaSupplement(device: device, session: session, ownsAndroidSession: ownsSession))
        defer { client.close() }
        try await run(client)
    }

    func testPublicMetadataAndDynamicCodesWithoutCredentials() async throws {
        let host = "192.168.77.21"
        try await withClient(host: host, fixtures: [
            .init(body: Data(#"{"id":1,"result":[{"model":"XR-55A80L","serial":"S1234567","macAddr":"02:11:22:33:44:55"}]}"#.utf8)),
            .init(body: Data(#"{"id":2,"result":[{},[{"name":"Home","value":"AQID"}]]}"#.utf8))
        ]) { client in
            let identity = try await client.inspect()
            XCTAssertEqual(identity.serial, "S1234567")
            XCTAssertEqual(identity.macAddress, "02:11:22:33:44:55")
            let codes = try await client.remoteCodes()
            XCTAssertEqual(codes, ["Home": "AQID"])
            let requests = TVHTTPFixtureProtocol.requests(host: host)
            XCTAssertEqual(requests.count, 2)
            XCTAssertTrue(requests.allSatisfy { $0.url?.path == "/sony/system" && $0.httpMethod == "POST" })
            XCTAssertTrue(requests.allSatisfy { $0.value(forHTTPHeaderField: "X-Auth-PSK") == nil && $0.value(forHTTPHeaderField: "Authorization") == nil })
        }
    }

    func testAuthRequiredIsNotSilentlyRetried() async throws {
        let host = "192.168.77.22"
        try await withClient(host: host, fixtures: [.init(status: 401)]) { client in
            do {
                _ = try await client.inspect()
                XCTFail("Expected explicit authorization requirement")
            } catch TVControlError.permissionDenied(_) {
                XCTAssertEqual(TVHTTPFixtureProtocol.requests(host: host).count, 1)
            } catch { XCTFail("Unexpected error: \(error)") }
        }
    }

    func testMismatchedResponseIDFailsClosed() async throws {
        let host = "192.168.77.23"
        try await withClient(host: host, fixtures: [
            .init(body: Data(#"{"id":99,"result":[{"model":"XR","serial":"S1234567"}]}"#.utf8))
        ]) { client in
            do {
                _ = try await client.inspect()
                XCTFail("Expected invalid response")
            } catch TVControlError.invalidResponse {} catch { XCTFail("Unexpected error: \(error)") }
        }
    }

    func testRetiredSessionNeverStartsProbe() async throws {
        let host = "192.168.77.24"
        try await withClient(host: host, fixtures: [], ownsSession: { false }) { client in
            do {
                _ = try await client.inspect()
                XCTFail("Expected cancellation")
            } catch is CancellationError {
                XCTAssertTrue(TVHTTPFixtureProtocol.requests(host: host).isEmpty)
            } catch { XCTFail("Unexpected error: \(error)") }
        }
    }

    func testProvisionalIdentityAndPublicIPAreRejected() {
        let provisional = TVDevice(id: "androidtv-LivingRoom", name: "TV", platform: .androidTV, host: "192.168.77.25")
        XCTAssertNil(SonyBraviaSupplement(device: provisional, ownsAndroidSession: { true }))
        let publicHost = TVDevice(id: "androidtv-0123456789abcdef0123456789abcdef", name: "TV", platform: .androidTV, host: "203.0.113.10")
        XCTAssertNil(SonyBraviaSupplement(device: publicHost, ownsAndroidSession: { true }))
    }
}
#endif

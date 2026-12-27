import XCTest
@testable import Orbit

/// A pretend Samsung TV that only knows about the apps it's given.
private final class FakeSamsungApps: URLProtocol, @unchecked Sendable {
    final class State: @unchecked Sendable {
        private let lock = NSLock()
        private var _requests: [String] = []
        /// Requests left over from another test use another address.
        let host = "192.0.2.\(Int.random(in: 1...254))"
        var apps: [String: String] = [:]
        var isSilent = false
        var launchStatus = 200

        var requests: [String] { lock.withLock { _requests } }
        func record(_ request: URLRequest) {
            guard request.url?.host == host else { return }
            lock.withLock { _requests.append("\(request.httpMethod ?? "") \(request.url?.absoluteString ?? "")") }
        }
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var current = State()
    static var state: State {
        get { lock.withLock { current } }
        set { lock.withLock { current = newValue } }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let state = Self.state
        state.record(request)
        guard !state.isSilent, let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
            return
        }
        let id = url.lastPathComponent
        let name = state.apps[id]
        let status = name == nil ? 404 : request.httpMethod == "POST" ? state.launchStatus : 200
        let body = "{\"id\":\"\(id)\",\"name\":\"\(name ?? "")\",\"running\":false}"
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class SamsungAppsTests: XCTestCase {
    private var state: FakeSamsungApps.State { FakeSamsungApps.state }
    private var client: SamsungAppClient!

    override func setUp() {
        FakeSamsungApps.state = FakeSamsungApps.State()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeSamsungApps.self]
        client = SamsungAppClient(host: state.host, port: 8001, session: URLSession(configuration: configuration))
    }

    override func tearDown() { client.session.invalidateAndCancel() }

    func testListsOnlyWhatTheTVHasInCatalogOrder() async throws {
        state.apps = ["111299001912": "YouTube", "11101200001": "Netflix", "999": "Unknown"]
        let apps = try await client.installed()
        XCTAssertEqual(apps, [TVApp(id: "11101200001", name: "Netflix"), TVApp(id: "111299001912", name: "YouTube")])
        XCTAssertEqual(state.requests.count, SamsungAppCatalog.ids.count)
        XCTAssertTrue(state.requests.contains("GET http://\(state.host):8001/api/v2/applications/111299001912"))
    }

    func testOneAppWithTwoIDsIsListedOnce() async throws {
        state.apps = ["3201907018807": "Netflix", "11101200001": "Netflix"]
        let apps = try await client.installed()
        XCTAssertEqual(apps.map(\.id), ["3201907018807"])
    }

    func testASilentTVIsNotAskedAboutEveryApp() async {
        state.isSilent = true
        do {
            _ = try await client.installed()
            XCTFail("A silent TV listed apps")
        } catch TVControlError.unreachable {
            XCTAssertLessThan(state.requests.count, 12)
        } catch { XCTFail("Unexpected error: \(error)") }
    }

    func testOpensTheChosenApp() async throws {
        state.apps = ["111299001912": "YouTube"]
        try await client.launch(id: "111299001912")
        XCTAssertEqual(state.requests, ["POST http://\(state.host):8001/api/v2/applications/111299001912"])
    }

    func testRefusalAndSilenceDoNotLookLikeALostTV() async {
        state.apps = ["111299001912": "YouTube"]
        state.launchStatus = 403
        for silent in [false, true] {
            state.isSilent = silent
            do {
                try await client.launch(id: "111299001912")
                XCTFail("Reported as opened")
            } catch let error as TVControlError {
                guard case .rejected = error else { return XCTFail("Unexpected error: \(error)") }
                XCTAssertFalse(error.affectsConnectionState)
            } catch { XCTFail("Unexpected error: \(error)") }
        }
    }

    func testUnknownIDsNeverReachTheTV() async {
        do {
            try await client.launch(id: "../../v2/")
            XCTFail("An unknown ID was sent")
        } catch TVControlError.unsupported {
            XCTAssertEqual(state.requests, [])
        } catch { XCTFail("Unexpected error: \(error)") }
    }

    func testCatalogHasNoRepeats() {
        XCTAssertEqual(Set(SamsungAppCatalog.ids).count, SamsungAppCatalog.ids.count)
    }
}

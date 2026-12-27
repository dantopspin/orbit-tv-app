import XCTest
@testable import Orbit

final class SwipeStepsTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 0)

    /// Feeds (x, y, milliseconds) and returns the presses.
    private func swipe(_ points: [(CGFloat, CGFloat, Double)]) -> [RemoteCommand] {
        var steps = SwipeSteps()
        return points.compactMap {
            steps.move(to: CGSize(width: $0.0, height: $0.1), at: start.addingTimeInterval($0.2 / 1000))?.command
        }
    }

    func testFirstStepComesEarlyAndTheNextNeedMoreRoom() {
        XCTAssertEqual(swipe([(17, 0, 0)]), [])
        XCTAssertEqual(swipe([(18, 0, 0), (49, 0, 200)]), [.right])
        XCTAssertEqual(swipe([(18, 0, 0), (50, 0, 200), (82, 0, 400)]), [.right, .right, .right])
    }

    func testOnlyTheFirstStepIsAFreshPress() {
        var steps = SwipeSteps()
        XCTAssertEqual(steps.move(to: CGSize(width: 0, height: -20), at: start)?.isRepeat, false)
        let next = steps.move(to: CGSize(width: 0, height: -60), at: start.addingTimeInterval(0.2))
        XCTAssertEqual(next?.isRepeat, true)
        XCTAssertEqual(next?.command, .up)
    }

    func testAFastFingerSkipsStepsInsteadOfSavingThem() {
        // 300 points in 80 ms, then a pause with a tiny move.
        XCTAssertEqual(swipe([(20, 0, 0), (120, 0, 30), (300, 0, 80), (301, 0, 100), (302, 0, 300)]), [.right, .right])
    }

    func testTurningBackAndTurningTheCorner() {
        XCTAssertEqual(swipe([(20, 0, 0), (55, 0, 200), (20, 0, 400)]), [.right, .right, .left])
        XCTAssertEqual(swipe([(20, 0, 0), (22, 40, 200)]), [.right, .down])
    }

    func testASlantedSwipeKeepsItsDirection() {
        XCTAssertEqual(swipe([(20, 15, 0), (52, 50, 200), (86, 85, 400)]), [.right, .right, .right])
    }
}

final class TVKeyPinTests: XCTestCase {
    private let id = "samsung-pin-test"

    override func tearDown() {
        TVKeyPin.remove(platform: .samsung, deviceID: id)
        PairingCredentialStore.remove(platform: .samsung, deviceID: id)
    }

    private func pair(_ key: String, trust: LocalTVTrust) {
        XCTAssertTrue(trust.accepts(key: key))
        trust.remember(.samsung, deviceID: id)
        try? PairingCredentialStore.save(["token": "t"], platform: .samsung, deviceID: id)
    }

    private var hasPairing: Bool {
        (try? PairingCredentialStore.load([String: String].self, platform: .samsung, deviceID: id)) != nil
    }

    func testAPairingFromAnOlderVersionGetsItsKeyOnTheNextConnection() {
        let trust = LocalTVTrust(host: "192.168.1.5")
        trust.expect(.samsung, deviceID: id, hasPairing: true)
        pair("a", trust: trust)
        XCTAssertEqual(TVKeyPin.load(platform: .samsung, deviceID: id).key, "a")
    }

    func testAnotherKeyIsTurnedAwayAndThePairingDropped() {
        let trust = LocalTVTrust(host: "192.168.1.5")
        pair("a", trust: trust)
        trust.expect(.samsung, deviceID: id, hasPairing: true)
        XCTAssertTrue(trust.accepts(key: "a"))
        XCTAssertNil(trust.refusal(.samsung, deviceID: id))

        XCTAssertFalse(trust.accepts(key: "b"))
        XCTAssertFalse(trust.accepts(key: nil))
        guard case .permissionDenied = trust.refusal(.samsung, deviceID: id) else { return XCTFail("Not refused") }
        XCTAssertFalse(hasPairing)
        // Reported once. The next try pairs again and learns the new key.
        XCTAssertNil(trust.refusal(.samsung, deviceID: id))
        trust.expect(.samsung, deviceID: id, hasPairing: false)
        pair("b", trust: trust)
        XCTAssertEqual(TVKeyPin.load(platform: .samsung, deviceID: id).key, "b")
    }

    func testATVThatKeepsChangingItsKeyIsLeftAlone() {
        let trust = LocalTVTrust(host: "192.168.1.5")
        for (old, new) in [("a", "b"), ("b", "c")] {
            pair(old, trust: trust)
            trust.expect(.samsung, deviceID: id, hasPairing: true)
            XCTAssertFalse(trust.accepts(key: new))
            XCTAssertNotNil(trust.refusal(.samsung, deviceID: id))
        }
        pair("c", trust: trust)
        trust.expect(.samsung, deviceID: id, hasPairing: true)
        XCTAssertTrue(trust.accepts(key: "d"))
    }

    func testChangesFarApartKeepTheCheck() {
        var pin = TVKeyPin()
        pin.keyChanged(at: Date(timeIntervalSince1970: 0))
        pin.keyChanged(at: Date(timeIntervalSince1970: TVKeyPin.renewalWindow * 10))
        XCTAssertFalse(pin.renewsItself)
        pin.keyChanged(at: Date(timeIntervalSince1970: TVKeyPin.renewalWindow * 10 + 60))
        XCTAssertTrue(pin.renewsItself)
    }

    func testOnlyHomeNetworkAddressesAreTrusted() {
        for host in ["10.0.0.4", "172.16.0.1", "192.168.0.20", "169.254.1.1"] {
            XCTAssertTrue(LocalTVTrust.isPrivateIPv4(host), host)
        }
        for host in ["8.8.8.8", "172.32.0.1", "192.168.1", "192.168.1.999", "10.x.0.0.1", "example.com"] {
            XCTAssertFalse(LocalTVTrust.isPrivateIPv4(host), host)
        }
    }
}

@MainActor
private final class OneMessageChannel: JSONWebSocketChannel {
    private var messages: [URLSessionWebSocketTask.Message]
    init(_ messages: [URLSessionWebSocketTask.Message]) { self.messages = messages }
    func resume() {}
    func cancel(with code: URLSessionWebSocketTask.CloseCode, reason: Data?) {}
    func receive() async throws -> URLSessionWebSocketTask.Message {
        guard !messages.isEmpty else {
            try await Task.sleep(nanoseconds: 60_000_000_000)
            throw CancellationError()
        }
        return messages.removeFirst()
    }
    func send(_ message: URLSessionWebSocketTask.Message, completionHandler: @escaping @Sendable (Error?) -> Void) {
        completionHandler(nil)
    }
    func sendPing(pongReceiveHandler: @escaping @Sendable (Error?) -> Void) { pongReceiveHandler(nil) }
}

private final class LongAnswer: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        // No length up front, like a TV that just keeps talking.
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: [:])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(repeating: 65, count: 2_000))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor
final class TVMessageLimitTests: XCTestCase {
    func testATooLongMessageEndsTheConnection() async {
        let transport = JSONWebSocketTransport(channel: OneMessageChannel([
            .data(Data(count: TVMessageLimit.message + 1))
        ]))
        defer { transport.disconnect() }
        let closed = expectation(description: "closed")
        transport.onUnexpectedClose = { _ in closed.fulfill() }
        transport.start()
        await fulfillment(of: [closed], timeout: 2)
    }

    func testALargeAppListStillFits() async throws {
        let list = Data(repeating: 32, count: 700_000)
        let transport = JSONWebSocketTransport(channel: OneMessageChannel([.data(list)]))
        defer { transport.disconnect() }
        transport.start()
        let received = try await transport.nextEvent(timeout: 2)
        XCTAssertEqual(received.count, list.count)
    }

    func testAnAnswerThatKeepsComingIsCutOff() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LongAnswer.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let request = URLRequest(url: URL(string: "http://192.0.2.1/")!)

        let (data, _) = try await session.data(for: request, atMost: 2_000)
        XCTAssertEqual(data.count, 2_000)
        do {
            _ = try await session.data(for: request, atMost: 1_999)
            XCTFail("A too long answer was read")
        } catch TVControlError.invalidResponse {}
    }
}

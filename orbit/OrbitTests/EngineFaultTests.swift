import XCTest
@testable import Orbit

// Pretend TVs that misbehave: lost connections, messages out of order, wrong
// codes and garbage. They live only in the tests, never in the app.

/// A TV's connection that follows a script, without a network.
@MainActor
private final class FaultyChannel: JSONWebSocketChannel {
    private struct Lost: Error {}
    /// Called with each message Orbit sends.
    var onSend: ((FaultyChannel, [String: Any]) -> Void)?
    private(set) var sent: [[String: Any]] = []
    private(set) var isClosed = false
    private var inbox: [Result<URLSessionWebSocketTask.Message, Error>] = []
    private var waiter: CheckedContinuation<URLSessionWebSocketTask.Message, Error>?

    func resume() {}

    func cancel(with code: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        isClosed = true
        waiter?.resume(throwing: CancellationError())
        waiter = nil
    }

    func receive() async throws -> URLSessionWebSocketTask.Message {
        if isClosed { throw CancellationError() }
        if !inbox.isEmpty { return try inbox.removeFirst().get() }
        return try await withCheckedThrowingContinuation { waiter = $0 }
    }

    func send(_ message: URLSessionWebSocketTask.Message, completionHandler: @escaping @Sendable (Error?) -> Void) {
        completionHandler(isClosed ? Lost() : nil)
        guard case .string(let text) = message,
              let root = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { return }
        sent.append(root)
        onSend?(self, root)
    }

    func sendPing(pongReceiveHandler: @escaping @Sendable (Error?) -> Void) { pongReceiveHandler(nil) }

    func say(_ json: String) { deliver(.success(.string(json))) }
    /// The connection ends without a goodbye.
    func drop() { deliver(.failure(Lost())) }
    /// Reading stops, though nobody at Orbit asked for it.
    func stopReading() { deliver(.failure(CancellationError())) }

    private func deliver(_ result: Result<URLSessionWebSocketTask.Message, Error>) {
        if let waiter {
            self.waiter = nil
            waiter.resume(with: result)
        } else {
            inbox.append(result)
        }
    }
}

@MainActor
private func problem(_ work: @MainActor () async throws -> Void) async -> Error? {
    do { try await work(); return nil } catch { return error }
}

private func isDenied(_ error: Error?) -> Bool {
    if case .permissionDenied = error as? TVControlError { return true }
    return false
}

@MainActor
private func eventually(_ what: String, _ condition: () -> Bool) async {
    for _ in 0..<300 where !condition() { try? await Task.sleep(nanoseconds: 5_000_000) }
    XCTAssertTrue(condition(), what)
}

@MainActor
final class DeadConnectionTests: XCTestCase {
    /// Without a reader every later answer would be lost, so the connection
    /// must end instead of looking healthy.
    func testAConnectionNobodyReadsIsClosed() async {
        let channel = FaultyChannel()
        let transport = JSONWebSocketTransport(channel: channel)
        var closes = 0
        transport.onUnexpectedClose = { _ in closes += 1 }
        transport.start()
        channel.stopReading()
        await eventually("The loss was never noticed") { !transport.isOpen }
        XCTAssertEqual(closes, 1)
    }

    func testClosingOnPurposeIsNotReportedAsALoss() async {
        let transport = JSONWebSocketTransport(channel: FaultyChannel())
        var closes = 0
        transport.onUnexpectedClose = { _ in closes += 1 }
        transport.start()
        await Task.yield()
        transport.disconnect()
        try? await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertEqual(closes, 0)
    }
}

// MARK: LG

@MainActor
final class LGCodePairingTests: XCTestCase {
    private var adapter: LGWebOSAdapter!
    private var channels: [FaultyChannel] = []
    private var replyToCode: ((FaultyChannel) -> Void)?
    private var id = ""

    override func setUp() async throws {
        let uuid = UUID().uuidString.lowercased()
        id = "lg-\(uuid)"
        let adapter = LGWebOSAdapter(device: TVDevice(
            id: "lg-192.168.1.40", name: "LG TV", platform: .lgWebOS, host: "192.168.1.40"
        ))
        adapter.makeTransport = { [weak self] _ in
            let channel = FaultyChannel()
            channel.onSend = { channel, message in
                switch message["type"] as? String {
                case "hello": channel.say(#"{"type":"hello","id":"orbit_hello","payload":{"deviceUUID":"\#(uuid)"}}"#)
                case "register":
                    let payload = message["payload"] as? [String: Any]
                    if payload?["client-key"] != nil {
                        channel.say(#"{"type":"registered","id":"register_0","payload":{}}"#)
                    } else {
                        channel.say(#"{"type":"response","id":"register_0","payload":{"pairingType":"PIN","returnValue":true}}"#)
                    }
                case "request" where message["uri"] as? String == "ssap://pairing/setPin":
                    self?.replyToCode?(channel)
                case "request" where (message["uri"] as? String)?.hasSuffix("getPointerInputSocket") == true:
                    let id = message["id"] as? String ?? ""
                    channel.say(#"{"type":"response","id":"\#(id)","payload":{"returnValue":true,"socketPath":"wss://192.168.1.40:3001/x"}}"#)
                default: break
                }
            }
            self?.channels.append(channel)
            return JSONWebSocketTransport(channel: channel)
        }
        adapter.makePointer = { _ in FaultyChannel() }
        self.adapter = adapter
    }

    override func tearDown() async throws {
        await adapter.disconnect()
        PairingCredentialStore.remove(platform: .lgWebOS, deviceID: id)
    }

    private var isPaired: Bool { LGWebOSAdapter.hasStoredCredential(for: adapter.device) }
    private var codes: [String] {
        channels.flatMap(\.sent).filter { $0["uri"] as? String == "ssap://pairing/setPin" }
            .compactMap { ($0["payload"] as? [String: Any])?["pin"] as? String }
    }

    private func askForCode() async throws {
        let info = try await adapter.connect()
        XCTAssertEqual(info.pairingRequirement, .pin(length: 8, message: LGWebOSAdapter.codeMessage))
        XCTAssertEqual(info.state, .connecting)
        XCTAssertFalse(isPaired, "Showing a code is not a pairing")
    }

    func testTheRightCodePairsOnTheSameConnection() async throws {
        replyToCode = {
            $0.say(#"{"type":"response","id":"orbit_pin","payload":{"returnValue":true}}"#)
            $0.say(#"{"type":"registered","id":"register_0","payload":{"client-key":"key-1"}}"#)
        }
        try await askForCode()
        let connections = channels.count
        try await adapter.pair(using: .pin("12345678"))
        XCTAssertEqual(codes, ["12345678"])
        XCTAssertEqual(channels.count, connections)
        XCTAssertTrue(isPaired)

        // The saved key works by itself from now on.
        let again = try await adapter.connect()
        XCTAssertEqual(again.state, .connected)
        XCTAssertEqual(codes.count, 1)
    }

    /// The two answers may come in either order, with other messages between.
    func testAnswersMayArriveInAnyOrder() async throws {
        replyToCode = {
            $0.say(#"{"type":"response","id":"something-else","payload":{}}"#)
            $0.say(#"{"type":"registered","id":"register_0","payload":{"client-key":"key-2"}}"#)
            $0.say(#"{"type":"response","id":"orbit_pin","payload":{"returnValue":true}}"#)
        }
        try await askForCode()
        try await adapter.pair(using: .pin("123456"))
        XCTAssertTrue(isPaired)
    }

    func testAWrongCodeSavesNothingAndANewOneCanBeAskedFor() async throws {
        replyToCode = { $0.say(#"{"type":"error","id":"orbit_pin","error":"403 Error!! invalid pin"}"#) }
        try await askForCode()
        let failure = await problem { try await self.adapter.pair(using: .pin("000000")) }
        XCTAssertTrue(isDenied(failure))
        XCTAssertFalse(isPaired)
        XCTAssertTrue(channels.allSatisfy(\.isClosed), "The used connection must not linger")

        replyToCode = { $0.say(#"{"type":"registered","id":"register_0","payload":{"client-key":"key-3"}}"#) }
        guard case .pin = try await adapter.pairingRequirement() else { return XCTFail("Expected a new code") }
        try await adapter.pair(using: .pin("111111"))
        XCTAssertTrue(isPaired)
    }

    func testTheTVLeavingWhileACodeIsTypedIsExplained() async throws {
        try await askForCode()
        channels.last?.drop()
        await eventually("The loss was never noticed") { self.channels.last?.isClosed == true }
        let failure = await problem { try await self.adapter.pair(using: .pin("12345678")) }
        XCTAssertTrue(isDenied(failure))
        XCTAssertEqual(codes, [])
    }

    func testClosingTheCodeScreenEndsTheWait() async throws {
        replyToCode = { _ in }
        try await askForCode()
        let pairing = Task { try await adapter.pair(using: .pin("12345678")) }
        await eventually("The code was never sent") { self.codes.count == 1 }
        await adapter.disconnect()
        let failure = await problem { try await pairing.value }
        XCTAssertTrue(failure is CancellationError, "\(String(describing: failure))")
        XCTAssertFalse(isPaired)
    }

    private func subscriptions(to uri: String) -> [String] {
        channels.flatMap(\.sent).filter { $0["type"] as? String == "subscribe" && $0["uri"] as? String == uri }
            .compactMap { $0["id"] as? String }
    }

    /// A TV that is still starting refuses at first. One more try, and none
    /// after a clear no.
    func testARefusedSubscriptionIsTriedOnceMore() async throws {
        adapter.renewalDelay = 0.02
        replyToCode = { $0.say(#"{"type":"registered","id":"register_0","payload":{"client-key":"key-4"}}"#) }
        try await askForCode()
        try await adapter.pair(using: .pin("12345678"))
        _ = try await adapter.connect()
        let playback = LGStateSubscription.playback.rawValue, input = LGStateSubscription.foreground.rawValue
        await eventually("Never subscribed") {
            !self.subscriptions(to: playback).isEmpty && !self.subscriptions(to: input).isEmpty
        }
        let channel = try XCTUnwrap(channels.first { !$0.isClosed && $0.sent.contains { $0["uri"] as? String == playback } })
        channel.say(#"{"type":"error","id":"\#(subscriptions(to: playback).last!)","error":"500 Application error"}"#)
        channel.say(#"{"type":"error","id":"\#(subscriptions(to: input).last!)","error":"401 insufficient permissions"}"#)
        let before = subscriptions(to: playback).count, refused = subscriptions(to: input).count
        await eventually("No second try") { self.subscriptions(to: playback).count == before + 1 }
        channel.say(#"{"type":"error","id":"\#(subscriptions(to: playback).last!)","error":"500 Application error"}"#)
        try await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertEqual(subscriptions(to: playback).count, before + 1)
        XCTAssertEqual(subscriptions(to: input).count, refused)
        XCTAssertFalse(channel.isClosed, "Something optional must not end the connection")
    }

    func testOnlyDigitsAreSent() async throws {
        try await askForCode()
        for code in ["", "12", "123456789", "12A456", "１２３４５６"] {
            let failure = await problem { try await self.adapter.pair(using: .pin(code)) }
            XCTAssertNotNil(failure, code)
        }
        XCTAssertEqual(codes, [])
        guard case .pin = try await adapter.pairingRequirement() else { return XCTFail("The code is still good") }
        XCTAssertEqual(channels.count, 2, "A typing mistake must not use up the code")
    }
}

// MARK: Samsung

#if DEBUG
@MainActor
final class SamsungHandshakeTests: XCTestCase {
    private let host = "192.168.77.60"
    private let id = "samsung-uuid:orbit-fault-test"
    private var channels: [FaultyChannel] = []
    private var session: URLSession!
    private var adapter: SamsungTizenAdapter!
    private var greeting: [String] = []

    override func setUp() async throws {
        let about = Data(#"{"device":{"OS":"Tizen","id":"uuid:orbit-fault-test","name":"TV","modelName":"QE55"}}"#.utf8)
        TVHTTPFixtureProtocol.install(Array(repeating: .init(body: about), count: 4), host: host)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [TVHTTPFixtureProtocol.self]
        session = URLSession(configuration: configuration)
        adapter = SamsungTizenAdapter(
            device: TVDevice(id: "samsung-\(host)", name: "TV", platform: .samsung, host: host), restSession: session
        )
        adapter.makeTransport = { [weak self] _ in
            let channel = FaultyChannel()
            self?.greeting.forEach(channel.say)
            self?.channels.append(channel)
            return JSONWebSocketTransport(channel: channel)
        }
    }

    override func tearDown() async throws {
        await adapter.disconnect()
        PairingCredentialStore.remove(platform: .samsung, deviceID: id)
        session.invalidateAndCancel()
        TVHTTPFixtureProtocol.remove(host: host)
    }

    private var isPaired: Bool { SamsungTizenAdapter.hasStoredCredential(for: adapter.device) }

    func testOtherMessagesBeforeTheAnswerAreNotARefusal() async throws {
        greeting = [#"{"event":"ms.channel.clientConnect"}"#, #"{"event":"ed.edenTV.update"}"#, "not json",
                    #"{"event":"ms.channel.connect","data":{"token":"1234"}}"#]
        let info = try await adapter.connect()
        XCTAssertEqual(info.state, .connected)
        XCTAssertTrue(isPaired)
    }

    func testItsStateIsReadUnlessAnotherTVAnswers() async throws {
        greeting = [#"{"event":"ms.channel.connect","data":{"token":"1234"}}"#]
        _ = try await adapter.connect()
        adapter.soundReader.http = VestelHTTP {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [TVHTTPFixtureProtocol.self]
            return configuration
        }
        func about(_ id: String) -> TVHTTPFixtureProtocol.Fixture {
            .init(body: Data(#"{"device":{"OS":"Tizen","id":"\#(id)","name":"TV","PowerState":"standby"}}"#.utf8))
        }
        let sound = TVHTTPFixtureProtocol.Fixture(
            body: Data("<a><CurrentVolume>8</CurrentVolume><CurrentMute>0</CurrentMute></a>".utf8)
        )
        TVHTTPFixtureProtocol.install([about("uuid:orbit-fault-test"), sound, sound], host: host)
        let state = await adapter.readState()
        XCTAssertEqual(state?.powerState, .off)
        XCTAssertEqual(state?.volume, 8)
        XCTAssertEqual(state?.muted, false)
        XCTAssertNil(state?.foregroundAppID)

        // No sound service, as on some models: the rest still counts.
        TVHTTPFixtureProtocol.install([about("uuid:orbit-fault-test"), .init(status: 404), .init(status: 404)], host: host)
        let quiet = await adapter.readState()
        XCTAssertEqual(quiet?.powerState, .off)
        XCTAssertNil(quiet?.volume)

        TVHTTPFixtureProtocol.install([about("uuid:someone-else"), sound, sound], host: host)
        let other = await adapter.readState()
        XCTAssertNil(other)
    }

    func testAClearNoAndAnUnansweredQuestionBothStop() async {
        for event in ["ms.channel.unauthorized", "ms.channel.timeOut"] {
            greeting = [#"{"event":"\#(event)"}"#]
            let failure = await problem { _ = try await self.adapter.connect() }
            XCTAssertTrue(isDenied(failure), event)
        }
        XCTAssertFalse(isPaired)
    }

    /// A message from a closed connection must not remove a working pairing.
    func testALateRemovalFromAnOldConnectionIsIgnored() async throws {
        greeting = [#"{"event":"ms.channel.connect","data":{"token":"1234"}}"#]
        _ = try await adapter.connect()
        let old = channels[0]
        _ = try await adapter.connect()
        XCTAssertEqual(channels.count, 2)
        old.say(#"{"event":"ms.channel.unauthorized"}"#)
        try await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertTrue(isPaired)

        channels[1].say(#"{"event":"ms.channel.unauthorized"}"#)
        await eventually("A real removal was missed") { !self.isPaired }
    }

    func testTextNeverContinuesOnANewConnection() async throws {
        greeting = [#"{"event":"ms.channel.connect"}"#]
        _ = try await adapter.connect()
        let first = channels[0]
        var reconnect: Task<Void, Error>?
        first.onSend = { [adapter] channel, _ in
            channel.onSend = nil
            reconnect = Task { _ = try await adapter?.connect() }
        }
        _ = await problem { try await self.adapter.send(text: "hi") }
        try await reconnect?.value
        XCTAssertEqual(channels.last?.sent.count, 0)
    }
}
#endif

// MARK: Presses

@MainActor
final class LatePressTests: XCTestCase {
    func testAPressThatWaitedTooLongIsDroppedButAReleaseIsNot() async {
        var time: TimeInterval = 100
        let queue = RemoteCommandQueue { time }
        var delivered: [String] = []
        queue.enqueue(command: .up, coalescing: false) {
            delivered.append("slow")
            time += 5
        }
        queue.enqueue(command: .power, coalescing: false) { delivered.append("late") }
        queue.enqueue(command: .volumeUp, coalescing: true) { delivered.append("late repeat") }
        queue.enqueue(command: .up, coalescing: false, isRelease: true) { delivered.append("release") }
        await queue.waitUntilIdle()
        XCTAssertEqual(delivered, ["slow", "release"])

        // A dropped repeat must not block the next one.
        XCTAssertTrue(queue.enqueue(command: .volumeUp, coalescing: true) { delivered.append("new") })
        await queue.waitUntilIdle()
        XCTAssertEqual(delivered.last, "new")
    }
}

// MARK: Android TV messages

final class AndroidTVGarbageTests: XCTestCase {
    /// The same numbers every time, so a failure can be repeated.
    private struct Dice: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return state ^ (state >> 29)
        }
    }

    @MainActor
    func testNoGarbageCrashesTheReaderOrGrowsWithoutLimit() {
        var dice = Dice(state: 42)
        for _ in 0..<3_000 {
            var reader = AndroidTVFrameReader()
            var field = AndroidTVTextField()
            for _ in 0..<4 {
                let bytes = (0..<Int.random(in: 0...80, using: &dice)).map { _ in UInt8.random(in: 0...255, using: &dice) }
                guard let messages = reader.append(Data(bytes)) else { break }
                for message in messages {
                    XCTAssertLessThanOrEqual(message.count, 65_536)
                    _ = AndroidTVAppLinkCodec.rejectedLink(message)
                    AndroidTVMessage(message).map { field.read($0) }
                }
            }
            _ = field.message(typing: "a")
        }
    }

    /// Every way a real message can be cut short is refused, not misread.
    func testAMessageCutShortIsRefused() throws {
        let volume = AndroidTVWire.number(6, 100) + AndroidTVWire.number(7, 10)
        let whole = AndroidTVWire.bytes(50, AndroidTVWire.text(3, "Box") + volume)
        XCTAssertNotNil(AndroidTVMessage(whole)?.bytes(50))
        for length in 1..<whole.count {
            XCTAssertNil(AndroidTVMessage(Array(whole.prefix(length)))?.bytes(50), "\(length)")
        }
    }

    func testTheLargestMessageIsAcceptedAndOneMoreByteIsNot() {
        var reader = AndroidTVFrameReader()
        XCTAssertEqual(reader.append(AndroidTVAppLinkCodec.frame(Data(count: 65_536)))?.first?.count, 65_536)
        var other = AndroidTVFrameReader()
        XCTAssertNil(other.append(AndroidTVAppLinkCodec.frame(Data(count: 65_537))))
    }
}

// MARK: Vizio

final class VizioInputTests: XCTestCase {
    private func envelope(_ items: String) throws -> SmartCastEnvelope {
        try SmartCastEnvelope(
            data: Data(#"{"STATUS":{"RESULT":"SUCCESS"},"ITEMS":\#(items)}"#.utf8), statusCode: 200)
    }

    func testInputsUseTheTVsOwnNamesAndLeaveOutHiddenOnes() throws {
        let inputs = try envelope("""
        [{"CNAME":"cast","NAME":"CAST","VALUE":{"NAME":"SMARTCAST"}},
         {"CNAME":"hdmi1","NAME":"HDMI-1","VALUE":{"NAME":"PS5"},"ENABLED":"TRUE"},
         {"CNAME":"hdmi2","NAME":"HDMI-2","VALUE":{"NAME":""}},
         {"CNAME":"comp","NAME":"COMP","ENABLED":"FALSE","VISIBLE":"FALSE"},
         {"CNAME":"current_input","NAME":"Current","VALUE":"HDMI-1","HASHVAL":7},
         {"NAME":"broken"}]
        """).inputs()
        XCTAssertEqual(inputs.map(\.input), [
            TVInput(id: "cast", name: "SMARTCAST"), TVInput(id: "hdmi1", name: "PS5"), TVInput(id: "hdmi2", name: "HDMI-2")
        ])
        XCTAssertTrue(inputs[1].names.contains("hdmi-1"), "The TV calls a renamed input by its old name")
    }

    func testTheCurrentInputNeedsItsNumber() throws {
        let current = try envelope(#"[{"CNAME":"current_input","VALUE":"HDMI-1","HASHVAL":4210}]"#).currentInput()
        XCTAssertEqual(current.name, "hdmi-1")
        XCTAssertEqual(current.hash, 4210)
        XCTAssertThrowsError(try envelope(#"[{"CNAME":"current_input","VALUE":"HDMI-1"}]"#).currentInput())
        XCTAssertThrowsError(try envelope("[]").currentInput())
    }
}

// MARK: Panasonic

/// A pretend Viera. Nothing here touches the network.
private final class FakeViera: URLProtocol, @unchecked Sendable {
    final class State: @unchecked Sendable {
        private let lock = NSLock()
        private var log: [(path: String, action: String, body: String)] = []
        var uuid = "4D454930-0200-1000-8001-020304050607"
        var maker = "Panasonic"
        var actions = ["X_SendKey", "X_GetAppList", "X_LaunchApp"]
        var status = 200
        /// Goes wrong only for buttons and apps.
        var error: URLError.Code?
        var requests: [(path: String, action: String, body: String)] { lock.withLock { log } }
        var presses: [String] { requests.filter { $0.action.contains("X_SendKey") }.map(\.body) }
        fileprivate func note(_ path: String, _ action: String, _ body: String) { lock.withLock { log.append((path, action, body)) } }
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var tvs: [String: State] = [:]

    static func plugIn(_ state: State, host: String) -> VestelHTTP {
        lock.withLock { tvs[host] = state }
        return VestelHTTP {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [FakeViera.self]
            return configuration
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, let tv = Self.lock.withLock({ Self.tvs[url.host ?? ""] }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        var body = ""
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            let count = stream.read(&buffer, maxLength: buffer.count)
            body = String(decoding: buffer.prefix(max(0, count)), as: UTF8.self)
            stream.close()
        }
        let action = request.value(forHTTPHeaderField: "SOAPAction") ?? ""
        tv.note(url.path, action, body)
        if let code = tv.error, url.path == "/nrc/control_0" { client?.urlProtocol(self, didFailWithError: URLError(code)); return }

        var status = 200
        let reply: String
        switch url.path {
        case "/nrc/ddd.xml":
            reply = "<root><device><friendlyName>Living Room</friendlyName><manufacturer>\(tv.maker)</manufacturer>"
                + "<UDN>uuid:\(tv.uuid)</UDN></device></root>"
        case "/nrc/sdd_0.xml":
            reply = "<scpd><actionList>" + tv.actions.map { "<action><name>\($0)</name></action>" }.joined() + "</actionList></scpd>"
        case "/nrc/control_0":
            status = tv.status
            reply = action.contains("X_GetAppList")
                ? "<X_AppList>vc_app:&apos;product_id=0010000200000001&apos;Netflix&apos;http://tv/icon.png</X_AppList>" : "<ok/>"
        default:
            status = 404
            reply = ""
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@MainActor
final class PanasonicTests: XCTestCase {
    private let id = "panasonic-4d454930-0200-1000-8001-020304050607"

    private func adapter(_ state: FakeViera.State, _ host: String, id: String? = nil) -> PanasonicVieraAdapter {
        PanasonicVieraAdapter(
            device: TVDevice(id: id ?? "panasonic-\(host)", name: "TV", platform: .panasonic, host: host),
            http: FakeViera.plugIn(state, host: host)
        )
    }

    func testConnectingReadsTheTVAndPressesNothing() async throws {
        let state = FakeViera.State()
        let remote = adapter(state, "192.168.1.90")
        let info = try await remote.connect()
        XCTAssertEqual(remote.device.id, id)
        XCTAssertEqual(TVReconnectIdentity.expectedID(for: remote.device), id)
        XCTAssertTrue(info.capabilities.contains(.appLaunching))
        XCTAssertEqual(state.requests.map(\.path), ["/nrc/ddd.xml", "/nrc/sdd_0.xml"])

        try await remote.send(.volumeUp)
        XCTAssertEqual(state.presses.count, 1)
        XCTAssertTrue(state.presses[0].contains("<X_KeyEvent>NRC_VOLUP-ONOFF</X_KeyEvent>"))
    }

    func testANewerEncryptedTVIsExplainedAndNeverListed() async {
        let state = FakeViera.State()
        state.actions.append("X_GetEncryptSessionId")
        let remote = adapter(state, "192.168.1.91")
        let failure = await problem { _ = try await remote.connect() }
        XCTAssertEqual(failure?.localizedDescription, PanasonicVieraAdapter.encryptedHelp)
        let listed = await PanasonicReader.find(host: "192.168.1.91", http: FakeViera.plugIn(state, host: "192.168.1.91"))
        XCTAssertNil(listed)
        XCTAssertEqual(state.presses, [])
    }

    func testOnlyAPanasonicWithAnIdentityCounts() async {
        for change: (FakeViera.State) -> Void in [{ $0.maker = "Other" }, { $0.uuid = "not-one" }, { $0.uuid = "" }] {
            let state = FakeViera.State()
            change(state)
            let found = await PanasonicReader.find(host: "192.168.1.92", http: FakeViera.plugIn(state, host: "192.168.1.92"))
            XCTAssertNil(found)
        }
        let outside = await PanasonicReader.find(host: "8.8.8.8", http: FakeViera.plugIn(.init(), host: "8.8.8.8"))
        XCTAssertNil(outside)
    }

    func testAnotherTVAtTheSavedAddressNeverGetsAPress() async throws {
        let state = FakeViera.State()
        let remote = adapter(state, "192.168.1.93")
        _ = try await remote.connect()
        try await remote.send(.up)
        state.uuid = "4D454930-0200-1000-8001-0A0B0C0D0E0F"
        let failure = await problem { try await remote.send(.power) }
        guard case .otherDevice = failure as? TVControlError else { return XCTFail("\(String(describing: failure))") }
        XCTAssertEqual(state.presses.count, 1)

        let saved = adapter(state, "192.168.1.93", id: id)
        let refused = await problem { _ = try await saved.connect() }
        guard case .otherDevice = refused as? TVControlError else { return XCTFail("\(String(describing: refused))") }
    }

    func testAPressIsNeverRepeatedAndFailuresAreToldApart() async throws {
        let state = FakeViera.State()
        let remote = adapter(state, "192.168.1.94")
        _ = try await remote.connect()
        state.error = .timedOut
        let lost = await problem { try await remote.send(.up) }
        guard case .unreachable = lost as? TVControlError else { return XCTFail("\(String(describing: lost))") }
        XCTAssertEqual(state.presses.count, 1)
        state.error = nil
        state.status = 403
        let off = await problem { try await remote.send(.up) }
        XCTAssertEqual(off?.localizedDescription, PanasonicVieraAdapter.remoteOffHelp)
        state.status = 500
        let refused = await problem { try await remote.send(.up) }
        guard case .rejected = refused as? TVControlError else { return XCTFail("\(String(describing: refused))") }
    }

    func testAppsComeFromTheTVAndOnlyThoseIDsAreSent() async throws {
        let state = FakeViera.State()
        let remote = adapter(state, "192.168.1.95")
        _ = try await remote.connect()
        let apps = try await remote.apps()
        XCTAssertEqual(apps, [TVApp(id: "product_id=0010000200000001", name: "Netflix")])
        try await remote.launch(app: apps[0])
        XCTAssertTrue(state.requests.last?.body.contains("product_id=0010000200000001") == true)
        let count = state.requests.count
        let injected = await problem {
            try await remote.launch(app: TVApp(id: "product_id=1</X_LaunchKeyword><x>", name: "Bad"))
        }
        XCTAssertNotNil(injected)
        XCTAssertEqual(state.requests.count, count)
    }

    func testEveryButtonHasItsOwnKey() {
        let keys = RemoteCommand.allCases.map(PanasonicWire.key)
        XCTAssertEqual(Set(keys).count, RemoteCommand.allCases.count)
    }
}

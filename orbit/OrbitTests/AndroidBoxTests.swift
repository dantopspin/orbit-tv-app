import CryptoKit
import Network
import Security
import XCTest
@testable import Orbit

/// A pretend Android TV box on this Mac's loopback interface. It speaks the
/// real protocol over real TLS, with the habits of generic firmware as switches.
@MainActor
final class FakeAndroidBox {
    struct Habits {
        /// Ends an unknown phone's connection instead of refusing its certificate.
        var hangsUpOnStrangers = false
        var namesItsMaker = true
        var reportsPower = true
        var reportsApp = true
        var reportsVolume = true
        /// Sends each pairing reply in one piece instead of length, then body.
        var sendsWholeReplies = false
        /// Android 9 and earlier. TLS 1.3 refuses a phone only after the
        /// connection already looks open.
        var usesOlderTLS = false
        var isPaired = false
        /// Accepts pairing codes on its pairing port.
        var allowsPairing = true
        /// Says that it can take text.
        var takesText = true
        var refusesApps = false
        /// How the box reacts to the voice key.
        var hears = true
    }

    var habits: Habits
    private(set) var keysPressed = 0
    /// Each key with what the finger did: 1 down, 2 up, 3 both.
    private(set) var keys: [[UInt8]] = []
    private(set) var typed: [[UInt8]] = []
    private(set) var appsAsked = 0
    private(set) var pongs = 0
    /// The voice messages that arrived: 30 start, 31 sound, 32 end.
    private(set) var voice: [Int] = []
    private(set) var pairingsStarted = 0
    private(set) var remoteConnections = 0
    private(set) var remotePort: UInt16 = 0
    private(set) var pairingPort: UInt16 = 0
    private var listeners: [NWListener] = []
    private var connections: [NWConnection] = []
    private let identity: SecIdentity
    private var phoneKey: SecKey?

    init(_ habits: Habits = Habits(), isAnotherBox: Bool = false) throws {
        self.habits = habits
        identity = try isAnotherBox ? Self.newIdentity() : AndroidTVIdentityProvider.loadOrCreateIdentity()
    }

    /// A key that no other box has, and that is saved nowhere.
    private static func newIdentity() throws -> SecIdentity {
        let key = try XCTUnwrap(SecKeyCreateRandomKey([
            kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: 2048
        ] as CFDictionary, nil))
        let certificate = try AndroidTVIdentityProvider.makeSelfSignedCertificate(privateKey: key)
        // Public on the Mac only, but iOS has it, too. The app never does this.
        typealias Create = @convention(c) (CFAllocator?, SecCertificate, SecKey) -> Unmanaged<SecIdentity>?
        let symbol = try XCTUnwrap(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "SecIdentityCreate"))
        return try XCTUnwrap(unsafeBitCast(symbol, to: Create.self)(nil, certificate, key)).takeRetainedValue()
    }

    func start(remotePort: UInt16 = 0, pairingPort: UInt16 = 0) async throws {
        self.remotePort = try await listen(on: remotePort, refusesStrangers: true) { [weak self] in self?.serveRemote($0) }
        self.pairingPort = try await listen(on: pairingPort, refusesStrangers: false) { [weak self] in self?.servePairing($0) }
    }

    func stop() {
        connections.forEach { $0.cancel() }
        listeners.forEach { $0.cancel() }
        connections = []
        listeners = []
    }

    func dropConnections() {
        connections.forEach { $0.cancel() }
        connections = []
    }

    func ping(_ value: UInt8) {
        connections.last.map { send([0x42, 0x02, 0x08, value], on: $0) }
    }

    func say(_ body: [UInt8]) {
        connections.last.map { send(body, on: $0) }
    }

    /// Opens a text field on the box, the way Android TV announces one.
    func openTextField(app: UInt8, field number: UInt8) {
        let body = field([0x0a], [0x08, app]) + field([0x12], [0x08, number])
        connections.last.map { send(field([0xa2, 0x01], body), on: $0) }
    }

    /// The code the box shows: a check byte, then four digits of its choice.
    var code: String {
        String(format: "%02X1234", secret[0])
    }

    private var secret: [UInt8] {
        // An independent copy of the calculation, for 2048-bit RSA keys.
        guard let phoneKey, let boxKey = try? AndroidTVIdentityProvider.publicKey(from: identity) else { return [0] }
        var input = Data()
        for key in [phoneKey, boxKey] {
            guard let data = SecKeyCopyExternalRepresentation(key, nil) as Data? else { return [0] }
            input += data.subdata(in: 9..<265) + data.suffix(3)
        }
        return Array(SHA256.hash(data: input + Data([0x12, 0x34])))
    }

    private func listen(
        on port: UInt16, refusesStrangers: Bool, serve: @escaping @MainActor @Sendable (NWConnection) -> Void
    ) async throws -> UInt16 {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        sec_protocol_options_set_local_identity(options, try XCTUnwrap(sec_identity_create(identity)))
        sec_protocol_options_set_peer_authentication_required(options, true)
        if habits.usesOlderTLS { sec_protocol_options_set_max_tls_protocol_version(options, .TLSv12) }
        sec_protocol_options_set_verify_block(options, { [weak self] _, trust, complete in
            MainActor.assumeIsolated {
                self?.phoneKey = SecTrustCopyKey(sec_trust_copy_ref(trust).takeRetainedValue())
                guard let habits = self?.habits else { return complete(false) }
                complete(!refusesStrangers || habits.isPaired || habits.hangsUpOnStrangers)
            }
        }, .main)

        let parameters = NWParameters(tls: tls)
        parameters.allowLocalEndpointReuse = true
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port) ?? .any)
        let listener = try NWListener(using: parameters)
        listeners.append(listener)
        listener.newConnectionHandler = { [weak self] connection in
            MainActor.assumeIsolated {
                self?.connections.append(connection)
                connection.stateUpdateHandler = { state in
                    if case .ready = state { MainActor.assumeIsolated { serve(connection) } }
                }
                connection.start(queue: .main)
            }
        }
        return try await listener.startAndWait()
    }

    // MARK: The remote service

    private func serveRemote(_ connection: NWConnection) {
        remoteConnections += 1
        guard habits.isPaired else {
            connection.cancel()
            return
        }

        var info = text(0x0a, "X96Q PRO")
        if habits.namesItsMaker { info += text(0x12, "Maker") }
        info += [0x18, 0x01]
        info += text(0x22, "11")
        info += text(0x2a, "com.google.android.tv.remote.service")
        info += text(0x32, "5.0.396643028")
        let features: [UInt8] = [0x08, habits.takesText ? 0xee : 0xea, 0x04]
        send(field([0x0a], features + field([0x12], info)), on: connection)

        read(connection) { [weak self] message in
            guard let self else { return }
            switch message.first {
            case 0x0a: send(field([0x12], []), on: connection)
            case 0x12:
                if habits.reportsPower { send([0xc2, 0x02, 0x02, 0x08, 0x01], on: connection) }
                if habits.reportsApp {
                    send(field([0xa2, 0x01], field([0x0a], text(0x62, "com.google.launcher"))), on: connection)
                }
                if habits.reportsVolume {
                    var volume: [UInt8] = [0x08, 0x02, 0x10, 0x02]
                    volume += text(0x1a, "X96Q PRO")
                    volume += [0x20, 0x02, 0x28, 0x00, 0x30, 0x64, 0x38, 0x0a, 0x40, 0x00]
                    send(field([0x92, 0x03], volume), on: connection)
                }
            case 0x4a: pongs += 1
            case 0x52:
                keysPressed += 1
                keys.append([message[3], message.last!])
                if message.dropFirst(2).first == 0x08, message.dropFirst(3).first == 84, habits.hears { startListening() }
            case 0xf2, 0xfa: voice.append(message.first == 0xf2 ? 30 : 31)
            case 0x82: voice.append(32)
            case 0xaa: typed.append(message)
            case 0xd2:
                appsAsked += 1
                if habits.refusesApps {
                    send(field([0x1a], [0x08, 0x01] + field([0x12], message)), on: connection)
                }
            default: break
            }
        }
    }

    /// Session 7, in field 30.
    func startListening() {
        guard let connection = connections.last else { return }
        send(field([0xf2, 0x01], [0x08, 0x07]), on: connection)
    }

    // MARK: The pairing service

    private func servePairing(_ connection: NWConnection) {
        guard habits.allowsPairing else {
            connection.cancel()
            return
        }

        pairingsStarted += 1
        let ok: [UInt8] = [0x08, 0x02, 0x10, 0xc8, 0x01]
        read(connection) { [weak self] message in
            guard let self else { return }
            @MainActor func reply(_ body: [UInt8]) {
                guard !habits.sendsWholeReplies else { return send(body, on: connection, whole: true) }
                // Certified TVs write the length first and the body a moment later.
                connection.send(content: Data([UInt8(body.count)]), completion: .idempotent)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) {
                    connection.send(content: Data(body), completion: .idempotent)
                }
            }

            let body = Array(message.dropFirst(5))
            if body.first == 0x52 {
                reply(ok + [0x5a, 0x00])
            } else if body.starts(with: [0xa2, 0x01]) {
                reply(ok + field([0xa2, 0x01], field([0x12], [0x08, 0x03, 0x10, 0x06]) + [0x18, 0x02]))
            } else if body.starts(with: [0xf2, 0x01]) {
                reply(ok + [0xfa, 0x01, 0x00])
            } else if body.starts(with: [0xc2, 0x02]) {
                if Array(body.suffix(32)) == secret {
                    habits.isPaired = true
                    // The secret's reply always arrived in one piece.
                    send(ok + field([0xca, 0x02], field([0x0a], secret)), on: connection, whole: true)
                } else {
                    reply([0x08, 0x02, 0x10, 0x92, 0x03])
                }
            }
        }
    }

    // MARK: Messages

    private func field(_ tag: [UInt8], _ body: [UInt8]) -> [UInt8] { tag + [UInt8(body.count)] + body }
    private func text(_ tag: UInt8, _ value: String) -> [UInt8] { field([tag], Array(value.utf8)) }

    private func send(_ body: [UInt8], on connection: NWConnection, whole: Bool = false) {
        let length = [UInt8(body.count)]
        for piece in whole ? [length + body] : [length, body] {
            connection.send(content: Data(piece), completion: .idempotent)
        }
    }

    private func read(
        _ connection: NWConnection, before: Int = 0, shift: Int = 0,
        handle: @escaping @MainActor @Sendable ([UInt8]) -> Void
    ) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { [weak self] length, _, _, _ in
            MainActor.assumeIsolated {
                guard let byte = length?.first.map(Int.init), before + byte > 0 else { return }
                // Long messages give their length in several steps of 7 bits.
                let count = before + (byte & 0x7f) << shift
                guard byte < 0x80 else {
                    self?.read(connection, before: count, shift: shift + 7, handle: handle)
                    return
                }
                connection.receive(minimumIncompleteLength: count, maximumLength: count) { [weak self] body, _, _, _ in
                    MainActor.assumeIsolated {
                        guard let body else { return }
                        handle(Array(body))
                        self?.read(connection, handle: handle)
                    }
                }
            }
        }
    }
}

extension NWListener {
    /// The pretend TV itself didn't start, which says nothing about Orbit.
    struct NeverListened: Error {}

    /// Returns the port once it takes connections. It is 0 until then.
    func startAndWait() async throws -> UInt16 {
        let (states, report) = AsyncStream<State>.makeStream()
        stateUpdateHandler = { report.yield($0) }
        start(queue: .main)
        let giveUp = Task {
            try await Task.sleep(nanoseconds: 20_000_000_000)
            report.finish()
        }
        defer { giveUp.cancel() }
        for await state in states {
            switch state {
            case .ready: return try XCTUnwrap(port?.rawValue)
            case .failed(let error): throw error
            default: break
            }
        }
        throw NeverListened()
    }
}

@MainActor
final class AndroidBoxTests: XCTestCase {
    private var box: FakeAndroidBox!
    private var adapters: [AndroidTVAdapter] = []

    override func tearDown() async throws {
        for adapter in adapters {
            PairingCredentialStore.remove(platform: .androidTV, deviceID: adapter.device.id)
            await adapter.disconnect()
        }
        adapters = []
        box?.stop()
        box = nil
    }

    private func start(_ change: (inout FakeAndroidBox.Habits) -> Void = { _ in }) async throws {
        var habits = FakeAndroidBox.Habits()
        change(&habits)
        box = try FakeAndroidBox(habits)
        try await box.start()
    }

    private func makeAdapter(
        id: String = "box", expecting: String? = nil, silence: TimeInterval = 16, write: AndroidTVLink.Writer? = nil
    ) -> AndroidTVAdapter {
        var ports = AndroidTVPorts(remote: box.remotePort, pairing: box.pairingPort)
        if let write { (ports.write, ports.writeLimit) = (write, 0.2) }
        let adapter = AndroidTVAdapter(
            device: TVDevice(id: id, name: "Box", platform: .androidTV, host: "127.0.0.1"),
            expectedIdentity: expecting,
            ports: ports,
            silence: silence
        )
        adapters.append(adapter)
        return adapter
    }

    private func eventually(_ what: String, _ condition: () -> Bool) async throws {
        for _ in 0..<1000 where !condition() { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(condition(), what)
    }

    private func isPaired(_ id: String) -> Bool {
        (try? PairingCredentialStore.load([String: Double].self, platform: .androidTV, deviceID: id)) != nil
    }

    /// Goes from a phone the box has never seen to a working button.
    private func pairAndPress() async throws {
        let adapter = makeAdapter()
        let info = try await adapter.connect()
        guard case .pin = info.pairingRequirement else { return XCTFail("Expected a code, got \(info)") }
        try await adapter.pair(using: .pin(box.code))
        try await adapter.send(.up)
        try await eventually("The box never saw the button") { box.keysPressed == 1 }
        XCTAssertEqual(box.pairingsStarted, 1)
    }

    private func connectAndPress() async throws {
        let info = try await makeAdapter().connect()
        XCTAssertEqual(info.state, .connected)
        try await adapters[0].send(.home)
        try await eventually("The box never saw the button") { box.keysPressed == 1 }
        XCTAssertEqual(box.pairingsStarted, 0)
    }

    // MARK: A phone the box doesn't know

    func testNewPhoneIsRefusedLateAndGetsACode() async throws {
        try await start()
        try await pairAndPress()
    }

    func testNewPhoneIsRefusedDuringTheHandshakeAndGetsACode() async throws {
        try await start { $0.usesOlderTLS = true }
        try await pairAndPress()
    }

    func testBoxThatHangsUpOnStrangersGetsACode() async throws {
        try await start { $0.hangsUpOnStrangers = true }
        try await pairAndPress()
    }

    func testPairingRepliesMayArriveInOnePiece() async throws {
        try await start { $0.sendsWholeReplies = true }
        try await pairAndPress()
    }

    func testWrongCodeShowsANewOneThatWorks() async throws {
        try await start()
        let adapter = makeAdapter()
        _ = try await adapter.connect()
        let wrong = box.code.hasPrefix("00") ? "111234" : "001234"

        do {
            try await adapter.pair(using: .pin(wrong))
            XCTFail("A wrong code was accepted")
        } catch TVControlError.permissionDenied(let message) {
            XCTAssertTrue(message.contains("new code"), message)
        }

        XCTAssertFalse(box.habits.isPaired)
        try await adapter.pair(using: .pin(box.code))
        try await adapter.send(.up)
        try await eventually("The box never saw the button") { box.keysPressed == 1 }
    }

    func testNoPairingServiceFailsInsteadOfAskingForACode() async throws {
        try await start { $0.hangsUpOnStrangers = true; $0.allowsPairing = false }
        do {
            let info = try await makeAdapter().connect()
            XCTFail("Expected a failure, got \(info)")
        } catch is TVControlError {}
    }

    // MARK: A phone the box knows

    func testKnownPhoneConnectsWithoutACodeAndIsRemembered() async throws {
        try await start { $0.isPaired = true }
        try await connectAndPress()
        XCTAssertTrue(isPaired(adapters[0].device.id))
    }

    func testBoxMayLeaveOutItsMaker() async throws {
        try await start { $0.isPaired = true; $0.namesItsMaker = false }
        try await connectAndPress()
    }

    func testBoxMayNotReportVolumeOrApp() async throws {
        try await start { $0.isPaired = true; $0.reportsVolume = false; $0.reportsApp = false }
        try await connectAndPress()
    }

    func testBoxMayNeverSayThatItStarted() async throws {
        try await start {
            $0.isPaired = true; $0.reportsPower = false; $0.reportsVolume = false; $0.reportsApp = false
        }
        try await connectAndPress()
    }

    func testConnectionAnswersPings() async throws {
        try await start { $0.isPaired = true }
        try await connectAndPress()
        box.ping(7)
        box.ping(66)
        try await eventually("Orbit didn't answer") { box.pongs == 2 }
    }

    func testLostConnectionIsReported() async throws {
        try await start { $0.isPaired = true }
        try await connectAndPress()
        let events = adapters[0].events
        box.dropConnections()
        for await event in events {
            guard case .disconnected = event else { continue }
            return
        }
        XCTFail("The loss was never reported")
    }

    /// Wi-Fi can vanish without a goodbye. Pings that stop are the only sign.
    func testSilenceAfterPingsIsALostConnection() async throws {
        try await start { $0.isPaired = true }
        let adapter = makeAdapter(silence: 0.4)
        _ = try await adapter.connect()
        // Without pings, silence means nothing.
        try await Task.sleep(nanoseconds: 700_000_000)
        try await adapter.send(.up)
        try await eventually("The box never saw the button") { box.keysPressed == 1 }

        let events = adapter.events
        box.ping(1)
        for await event in events {
            guard case .disconnected = event else { continue }
            return
        }
        XCTFail("The loss was never reported")
    }

    // MARK: Presses that can't arrive

    private func failure(_ work: () async throws -> Void) async -> TVControlError? {
        do { try await work(); return nil } catch { return error as? TVControlError }
    }

    func testNothingCountsAsSentOnceTheConnectionIsGone() async throws {
        try await start { $0.isPaired = true }
        try await connectAndPress()
        let adapter = adapters[0], events = adapter.events
        var losses = 0
        let counting = Task { @MainActor in
            for await event in events { if case .disconnected = event { losses += 1 } }
        }
        box.dropConnections()
        try await eventually("The loss was never reported") { losses == 1 }

        let results = [
            await failure { try await adapter.send(.up) },
            await failure { try await adapter.send(text: "hello") },
            await failure { try await adapter.launch(app: AndroidTVAppShortcuts.available[0]) },
            await failure { try await adapter.select(input: TVInput(id: "hdmi1", name: "HDMI 1")) },
            await failure { try await adapter.beginPress(.down) }
        ]
        for (index, result) in results.enumerated() {
            XCTAssertEqual(result?.affectsConnectionState, true, "Number \(index) counted as sent")
        }
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(losses, 1)
        counting.cancel()

        // A new connection brings none of it back.
        let again = makeAdapter(id: adapter.device.id)
        _ = try await again.connect()
        try await again.send(.up)
        try await eventually("The new press is missing") { box.keysPressed >= 2 }
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(box.keysPressed, 2)
        XCTAssertEqual(box.appsAsked, 0)
        XCTAssertEqual(box.typed.count, 0)
    }

    /// What the phone's network does with the next messages.
    private final class Wire {
        enum Trouble { case breaks, neverFinishes }
        var trouble: Trouble?
        private(set) var stuck = 0

        @MainActor func write(_ connection: NWConnection, _ data: Data, _ done: @escaping @Sendable (NWError?) -> Void) {
            switch trouble {
            case nil: connection.send(content: data, completion: .contentProcessed(done))
            case .breaks: DispatchQueue.main.async { done(.posix(.EPIPE)) }
            case .neverFinishes: stuck += 1
            }
        }
    }

    func testAPressThatBreaksOnTheWayFailsOnceAndIsNotRepeated() async throws {
        try await start { $0.isPaired = true }
        for trouble in [Wire.Trouble.breaks, .neverFinishes] {
            let wire = Wire(), adapter = makeAdapter(write: { wire.write($0, $1, $2) })
            _ = try await adapter.connect()
            let events = adapter.events, before = box.keysPressed
            var losses = 0
            let counting = Task { @MainActor in
                for await event in events { if case .disconnected = event { losses += 1 } }
            }
            wire.trouble = trouble
            let first = await failure { try await adapter.send(.power) }
            XCTAssertEqual(first?.affectsConnectionState, true, "\(trouble)")
            let second = await failure { try await adapter.send(.up) }
            XCTAssertEqual(second?.affectsConnectionState, true, "\(trouble)")
            try await eventually("\(trouble) was never reported") { losses == 1 }
            wire.trouble = nil
            _ = try await adapter.connect()
            try await adapter.send(.home)
            try await eventually("The new press is missing") { box.keysPressed > before }
            try await Task.sleep(nanoseconds: 50_000_000)
            XCTAssertEqual(box.keysPressed, before + 1, "\(trouble)")
            XCTAssertEqual(losses, 1, "\(trouble)")
            counting.cancel()
        }
    }

    /// The box has the press, and then the connection ends.
    func testALossRightAfterAPressReportsBothTruthfully() async throws {
        try await start { $0.isPaired = true }
        let adapter = makeAdapter()
        _ = try await adapter.connect()
        let events = adapter.events
        try await adapter.send(.up)
        try await eventually("The box never saw the button") { box.keysPressed == 1 }
        box.dropConnections()
        for await event in events { if case .disconnected = event { break } }
        let next = await failure { try await adapter.send(.up) }
        XCTAssertEqual(next?.affectsConnectionState, true)
        XCTAssertEqual(box.keysPressed, 1)
    }

    func testLeavingWhileAPressIsStuckEndsItAtOnce() async throws {
        try await start { $0.isPaired = true }
        let wire = Wire(), adapter = makeAdapter(write: { wire.write($0, $1, $2) })
        _ = try await adapter.connect()
        wire.trouble = .neverFinishes
        let press = Task { @MainActor in await self.failure { try await adapter.send(.up) } }
        try await eventually("The press never started") { wire.stuck == 1 }
        let started = Date.now
        await adapter.disconnect()
        let result = await press.value
        XCTAssertNotNil(result)
        XCTAssertLessThan(Date.now.timeIntervalSince(started), 0.15)
        XCTAssertEqual(box.keysPressed, 0)
    }

    /// A widget or the Watch: the kept connection died, and then a press fails.
    func testAShortcutNeverSaysDoneForAPressThatDidNotLeave() async throws {
        try await start { $0.isPaired = true }
        let device = TVDevice(id: "box", name: "Box", platform: .androidTV, host: "127.0.0.1")
        let session = TVShortcutSession(timeout: 5, settle: 0), wire = Wire()
        func press() async throws {
            try await session.run(.press(.mute, times: 1), on: device, staysConnected: { true }) {
                makeAdapter(write: { wire.write($0, $1, $2) })
            }
        }
        try await press()
        try await eventually("The first press") { box.keysPressed == 1 }
        box.dropConnections()
        try await eventually("Never noticed") { !adapters[0].isOpen }
        try await press()
        try await eventually("The second press") { box.keysPressed == 2 }

        wire.trouble = .breaks
        do {
            try await press()
            XCTFail("Said done")
        } catch {
            XCTAssertEqual(error as? TVShortcutError, .unreachable("Box"))
        }
        wire.trouble = nil
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(box.keysPressed, 2)
        XCTAssertEqual(adapters.count, 2)
    }

    // MARK: Held buttons

    func testAHoldEndsOnceAndOnlyOnTheConnectionItBeganOn() async throws {
        try await start { $0.isPaired = true }
        let down: [UInt8] = [20, 1], up: [UInt8] = [20, 2]
        let wire = Wire(), adapter = makeAdapter(write: { wire.write($0, $1, $2) })

        _ = try await adapter.connect()
        try await adapter.beginPress(.down)
        try await adapter.beginPress(.down)
        try await adapter.endPress(.down)
        try await adapter.endPress(.down)
        try await eventually("Never let go") { box.keys == [down, up] }

        // Leaving lets go by itself.
        try await adapter.beginPress(.down)
        await adapter.disconnect()
        try await adapter.endPress(.down)
        try await eventually("Leaving didn't let go") { box.keys == [down, up, down, up] }

        // Lost while held, a start that failed, and a release that failed.
        for step in 0..<3 {
            _ = try await adapter.connect()
            let before = box.keys
            if step == 1 { wire.trouble = .breaks }
            let begin = await failure { try await adapter.beginPress(.down) }
            XCTAssertEqual(begin != nil, step == 1)
            if step != 1 { try await eventually("Never held") { box.keys == before + [down] } }
            if step == 0 {
                let events = adapter.events
                box.dropConnections()
                for await event in events { if case .disconnected = event { break } }
            }
            if step == 2 { wire.trouble = .breaks }
            let end = await failure { try await adapter.endPress(.down) }
            XCTAssertEqual(end?.affectsConnectionState, true, "\(step) counted as let go")
            wire.trouble = nil

            // The next connection gets neither the hold nor its end.
            let after = box.keys
            _ = try await adapter.connect()
            try await adapter.endPress(.down)
            try await adapter.send(.up)
            try await eventually("\(step): no new press") { box.keys.count > after.count }
            XCTAssertEqual(box.keys, after + [[19, 3]], "\(step)")
        }
    }

    // MARK: Another address

    /// Box A gets a new address, and box B the old one. Both announce
    /// themselves, along with old and wrong announcements.
    func testABoxThatMovedIsFoundByItsKeyAndTheOtherOneIsLeftAlone() async throws {
        let keys = [
            AppSettings.Keys.savedDevices, AppSettings.Keys.selectedDeviceID, AppSettings.Keys.freeDeviceID,
            AppSettings.Keys.lastConnectedAt, AppSettings.Keys.lastReachedTV, AppSettings.Keys.pairedHistoryIDs
        ]
        for knowsOrbit in [false, true] {
            keys.forEach(UserDefaults.standard.removeObject)
            defer { keys.forEach(UserDefaults.standard.removeObject) }
            let old = "192.168.90.10", new = "192.168.90.20", third = "192.168.90.30"
            box = try FakeAndroidBox()
            try await box.start()
            let other = try FakeAndroidBox(.init(isPaired: knowsOrbit), isAnotherBox: true)
            try await other.start()
            defer { other.stop(); box.stop() }

            // Paired once, with a code, at the old address.
            func ports(_ box: FakeAndroidBox) -> AndroidTVPorts {
                AndroidTVPorts(host: "127.0.0.1", remote: box.remotePort, pairing: box.pairingPort)
            }
            let first = AndroidTVAdapter(
                device: TVDevice(id: "androidtv-\(old)", name: "Box", platform: .androidTV, host: old), ports: ports(box)
            )
            adapters.append(first)
            _ = try await first.connect()
            try await first.pair(using: .pin(box.code))
            await first.disconnect()
            let id = first.device.id
            XCTAssertTrue(isPaired(id))

            // Now A is at the new address, and B at the old one and a third.
            let nowhere = AndroidTVPorts(host: "127.0.0.1", remote: 1, pairing: 1)
            let places = [old: ports(other), third: ports(other), new: ports(box)]
            let where_: @Sendable (String) -> AndroidTVPorts = { places[$0] ?? nowhere }
            let model = AppModel.offline()
            var made: [AndroidTVAdapter] = []
            model.makeAdapter = { device, expected in
                let adapter = AndroidTVAdapter(device: device, expectedIdentity: expected, ports: where_(device.host))
                made.append(adapter)
                return adapter
            }
            var searches = 0
            model.findMoved = { saved, expected in
                searches += 1
                let announced = AsyncStream<TVDevice> { stream in
                    func say(_ name: String, _ host: String) {
                        stream.yield(TVDevice(id: "androidtv-\(name)", name: name, platform: .androidTV, host: host))
                    }
                    say("Box", old)                      // A's old announcement
                    say("Grandma’s TV", third)           // B with A's name
                    say("Box", "192.168.90.99")          // nobody
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                        say("Renamed", new); say("Renamed", new)
                        stream.finish()
                    }
                }
                return await TVReconnectDiscovery.findAndroidTV(saved: saved, expectedID: expected, announced: announced, ports: where_)
            }
            model.deviceStore.addOrUpdate(TVDevice(id: id, name: "Box", platform: .androidTV, host: old))
            model.deviceStore.rename(try XCTUnwrap(model.deviceStore.devices.first), to: "Grandma’s TV")
            model.deviceStore.setRoomName(for: id, to: "Kitchen")
            UserDefaults.standard.set(id, forKey: AppSettings.Keys.freeDeviceID)
            model.markConnected(id)
            let pairings = box.pairingsStarted, otherPairings = other.pairingsStarted

            let started = Date.now
            model.connect()
            try await eventually("Never found again") { model.connectionState == .connected }
            print("SPEED Android TV found at its new address: \(Int(Date.now.timeIntervalSince(started) * 1000)) ms")
            XCTAssertTrue(model.send(.up))
            try await eventually("The press is missing") { box.keysPressed == 1 }

            XCTAssertEqual(other.keysPressed, 0)
            XCTAssertEqual(other.pairingsStarted, otherPairings, "Another box showed a code")
            XCTAssertEqual(box.pairingsStarted, pairings, "Paired a second time")
            XCTAssertTrue(isPaired(id))
            XCTAssertEqual(searches, 1)
            let saved = model.deviceStore.devices
            XCTAssertEqual(saved.map { [$0.id, $0.host, $0.name, $0.roomName ?? ""] }, [[id, new, "Grandma’s TV", "Kitchen"]])
            XCTAssertFalse(model.purchases.isPremium)
            XCTAssertEqual(UserDefaults.standard.string(forKey: AppSettings.Keys.freeDeviceID), id)

            for adapter in made { await adapter.disconnect() }
            model.forget(saved[0])
            PairingCredentialStore.remove(platform: .androidTV, deviceID: id)
        }
    }

    /// The search is still running when the customer picks another TV.
    func testASearchThatEndsLateChangesNothing() async throws {
        let keys = [AppSettings.Keys.savedDevices, AppSettings.Keys.selectedDeviceID, AppSettings.Keys.freeDeviceID,
                    AppSettings.Keys.lastConnectedAt, AppSettings.Keys.lastReachedTV, AppSettings.Keys.pairedHistoryIDs]
        keys.forEach(UserDefaults.standard.removeObject)
        defer { keys.forEach(UserDefaults.standard.removeObject) }
        let id = "androidtv-" + String(repeating: "a", count: 32)
        let mine = TVDevice(id: id, name: "Mine", platform: .androidTV, host: "192.168.90.10")
        let next = TVDevice(id: "samsung-next", name: "Next", platform: .samsung, host: "192.168.90.11")
        let model = AppModel.offline(owned: { [OwnedPurchase(productID: "orbit.lifetime")] })
        await model.purchases.refreshEntitlements()
        model.makeAdapter = { device, _ in
            let tv = PretendTV(device)
            if device.id == id { tv.connectError = TVControlError.otherDevice }
            return tv
        }
        var found: CheckedContinuation<TVDevice?, Never>?
        model.findMoved = { _, _ in await withCheckedContinuation { found = $0 } }
        model.deviceStore.addOrUpdate(next)
        model.deviceStore.addOrUpdate(mine)
        model.deviceStore.select(mine)
        model.connect()
        try await eventually("Never searched") { found != nil }
        model.activate(next)
        try await eventually("Never changed") { model.connectionState == .connected }
        var moved = mine
        moved.host = "192.168.90.20"
        found?.resume(returning: moved)
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(model.currentDevice?.id, next.id)
        XCTAssertEqual(model.deviceStore.devices.first { $0.id == id }?.host, mine.host)
        model.deviceStore.devices.forEach(model.forget)
    }

    // MARK: Voice

    func testSpokenWordsReachTheBox() async throws {
        try await start { $0.isPaired = true }
        let adapter = makeAdapter()
        _ = try await adapter.connect()
        let voice = try await adapter.startVoice()
        do {
            _ = try await adapter.startVoice()
            XCTFail("Two questions at once")
        } catch {}
        voice.send(Data(count: 9_000))
        voice.send(Data(count: 500))
        voice.finish()
        try await eventually("The box didn't hear everything") { box.voice == [30, 31, 31, 32] }
    }

    func testABoxThatListensTooLateIsToldToStop() async throws {
        try await start { $0.isPaired = true; $0.hears = false }
        let adapter = makeAdapter()
        _ = try await adapter.connect()
        do {
            _ = try await adapter.startVoice()
            XCTFail("Nobody was listening")
        } catch TVControlError.rejected {}
        box.startListening()
        try await eventually("The box was left listening") { box.voice == [32] }
    }

    // MARK: What the box reports

    func testVolumeMuteAndPowerAreReported() async throws {
        try await start { $0.isPaired = true }
        let adapter = makeAdapter()
        _ = try await adapter.connect()
        try await eventually("No volume") { adapter.liveState.volume == 10 }
        XCTAssertEqual(adapter.liveState.muted, false)
        XCTAssertEqual(adapter.liveState.powerState, .connected)

        box.say([0x92, 0x03, 0x04, 0x30, 0x64, 0x40, 0x01])
        try await eventually("Zero and muted") { adapter.liveState.volume == 0 && adapter.liveState.muted == true }
        box.say([0xc2, 0x02, 0x00])
        try await eventually("Never went off") { adapter.liveState.powerState == .off }
        box.say([0xc2, 0x02, 0x02, 0x08, 0x01])
        try await eventually("Never came back") { adapter.liveState.powerState == .connected }

        await adapter.disconnect()
        XCTAssertEqual(adapter.liveState, TVLiveState())
    }

    /// Some boxes never say that they are on. They must not be called off.
    func testABoxThatOnlyEverSaysOffIsNotBelieved() async throws {
        try await start { $0.isPaired = true; $0.reportsPower = false; $0.reportsVolume = false }
        let adapter = makeAdapter()
        _ = try await adapter.connect()
        box.say([0xc2, 0x02, 0x00])
        box.say([0x92, 0x03, 0x02, 0x38, 0x05])
        box.ping(1)
        try await eventually("No answer") { box.pongs == 1 }
        XCTAssertNil(adapter.liveState.powerState)
        XCTAssertNil(adapter.liveState.volume, "Without a highest level there is no volume")
    }

    // MARK: Typing and apps

    func testTypingCarriesTheOpenTextFieldsCounters() async throws {
        try await start { $0.isPaired = true }
        let info = try await makeAdapter().connect()
        XCTAssertTrue(info.capabilities.contains(.keyboard))
        box.openTextField(app: 7, field: 9)
        box.ping(1)
        try await eventually("Orbit didn't read the text field") { box.pongs == 1 }

        try await adapters[0].send(text: "hé😀")
        try await eventually("The box never got the text") { box.typed.count == 1 }
        // "hé😀" is 7 bytes, and 4 of the units Android counts.
        var expected: [UInt8] = [0xaa, 0x01, 23, 0x08, 7, 0x10, 9, 0x1a, 17, 0x08, 1, 0x12, 13]
        expected += [0x08, 4, 0x10, 4, 0x1a, 7]
        expected += Array("hé😀".utf8)
        XCTAssertEqual(box.typed.first, expected)
    }

    func testBoxThatCannotTakeTextOffersNoKeyboard() async throws {
        try await start { $0.isPaired = true; $0.takesText = false }
        let info = try await makeAdapter().connect()
        XCTAssertFalse(info.capabilities.contains(.keyboard))
        do {
            try await adapters[0].send(text: "a")
            XCTFail("Text was sent to a box that can't take it")
        } catch TVControlError.unsupported {}
    }

    func testButtonsWorkWhileAnAppOpens() async throws {
        try await start { $0.isPaired = true }
        let adapter = makeAdapter()
        _ = try await adapter.connect()
        let apps = try await adapter.apps()
        let app = try XCTUnwrap(apps.first)

        let started = ContinuousClock.now
        try await adapter.launch(app: app)
        try await adapter.send(.volumeUp)
        XCTAssertLessThan(started.duration(to: .now), .milliseconds(300))
        try await eventually("The button waited for the app") { box.keysPressed == 1 && box.appsAsked == 1 }
        try await adapter.confirmLaunch()
    }

    func testRefusedAppIsStillReported() async throws {
        try await start { $0.isPaired = true; $0.refusesApps = true }
        let adapter = makeAdapter()
        _ = try await adapter.connect()
        try await adapter.launch(app: TVApp(id: "netflix", name: "Netflix"))
        do {
            try await adapter.confirmLaunch()
            XCTFail("A refused app was reported as opened")
        } catch TVControlError.rejected {}
    }

    // MARK: A saved TV

    /// Saves the box the way the app does: by connecting to it once.
    private func save() async throws -> String {
        let adapter = makeAdapter()
        _ = try await adapter.connect()
        await adapter.disconnect()
        return adapter.device.id
    }

    func testSavedBoxThatForgotOrbitAsksToPairAgain() async throws {
        try await start { $0.isPaired = true }
        let id = try await save()
        box.habits.isPaired = false

        do {
            _ = try await makeAdapter(id: id, expecting: id).connect()
            XCTFail("A box that forgot Orbit connected")
        } catch TVControlError.permissionDenied {}
        // Reconnecting by itself must not put a code on the TV.
        XCTAssertEqual(box.pairingsStarted, 0)

        let info = try await makeAdapter(id: id, expecting: id).connect()
        guard case .pin = info.pairingRequirement else { return XCTFail("Expected a code") }
    }

    func testSavedBoxThatHangsUpOnceStaysPaired() async throws {
        try await start { $0.isPaired = true; $0.hangsUpOnStrangers = true }
        let id = try await save()
        box.habits.isPaired = false
        let adapter = makeAdapter(id: id, expecting: id)
        async let connection = adapter.connect()
        try await eventually("Orbit never tried") { box.remoteConnections == 2 }
        box.habits.isPaired = true

        let info = try await connection
        XCTAssertEqual(info.state, .connected)
        XCTAssertTrue(isPaired(id))
        XCTAssertEqual(box.pairingsStarted, 0)
    }

    func testManyConnectionsSendEachPressOnceAndLeaveNothingBehind() async throws {
        try await start { $0.isPaired = true }
        let id = try await save()
        adapters = []
        var leftovers: [() -> AnyObject?] = []
        let before = box.keysPressed
        for round in 1...15 {
            let remote = makeAdapter(id: id, expecting: id)
            adapters = []
            let info = try await remote.connect()
            XCTAssertEqual(info.pairingRequirement, .none)
            try await remote.send(.up)
            try await eventually("The box never saw press \(round)") { box.keysPressed == before + round }
            await remote.disconnect()
            do { try await remote.send(.down); XCTFail("A press left after disconnecting") } catch {}
            leftovers.append { [weak remote] in remote }
        }
        try await eventually("Old connections stay in memory") { leftovers.allSatisfy { $0() == nil } }
        XCTAssertEqual(box.keysPressed, before + 15)
        XCTAssertEqual(box.pairingsStarted, 0)
        PairingCredentialStore.remove(platform: .androidTV, deviceID: id)
    }

    func testStoppedRemoteServiceIsExplained() async throws {
        try await start { $0.isPaired = true }
        let id = try await save()
        box.stop()
        try await Task.sleep(nanoseconds: 200_000_000)

        do {
            _ = try await makeAdapter(id: id, expecting: id).connect()
            XCTFail("Connected to a stopped service")
        } catch TVControlError.transport(let message) {
            XCTAssertEqual(ConnectionProblem(message: message).title, "No remote service")
        }
        XCTAssertTrue(isPaired(id), "A stopped service must not cost the pairing")
    }

    func testADifferentBoxAtASavedAddressIsNeverPaired() async throws {
        try await start()
        let other = "androidtv-" + String(repeating: "0", count: 32)
        do {
            _ = try await makeAdapter(id: other, expecting: other).connect()
            XCTFail("A different box was accepted")
        } catch TVControlError.otherDevice {}
        XCTAssertEqual(box.pairingsStarted, 0)
    }
}

final class AndroidTVWireTests: XCTestCase {
    private func message(_ bytes: [UInt8]) throws -> AndroidTVMessage {
        try XCTUnwrap(AndroidTVMessage(bytes))
    }

    func testAnEchoedEditNeverReplacesTheRealCounters() throws {
        let inject: [UInt8] = [0xa2, 0x01, 8, 0x0a, 2, 0x08, 7, 0x12, 2, 0x08, 9]
        let echo: [UInt8] = [0xaa, 0x01, 4, 0x08, 1, 0x10, 2]
        let show: [UInt8] = [0xb2, 0x01, 4, 0x12, 2, 0x08, 11]

        var field = AndroidTVTextField()
        field.read(try message(echo))
        XCTAssertEqual(Array(field.message(typing: "a")[3..<7]), [0x08, 1, 0x10, 2])
        field.read(try message(inject))
        field.read(try message(echo))
        XCTAssertEqual(Array(field.message(typing: "a")[3..<7]), [0x08, 7, 0x10, 9])
        field.read(try message(show))
        XCTAssertEqual(Array(field.message(typing: "a")[3..<7]), [0x08, 7, 0x10, 11])
    }

    func testMessagesSurviveAnySplitOrJoin() throws {
        let first = [UInt8](repeating: 1, count: 200)
        let second: [UInt8] = [8, 2]
        let stream = AndroidTVAppLinkCodec.frame(Data(first)) + AndroidTVAppLinkCodec.frame(Data(second))

        var joined = AndroidTVFrameReader()
        XCTAssertEqual(joined.append(stream), [first, second])

        var split = AndroidTVFrameReader()
        var messages: [[UInt8]] = []
        for byte in stream { messages += try XCTUnwrap(split.append(Data([byte]))) }
        XCTAssertEqual(messages, [first, second])
    }

    func testImpossibleLengthEndsTheStream() {
        var reader = AndroidTVFrameReader()
        XCTAssertNil(reader.append(Data([0xff, 0xff, 0xff, 0x7f])))
        var endless = AndroidTVFrameReader()
        XCTAssertNil(endless.append(Data([0xff, 0xff, 0xff, 0xff, 0xff])))
    }

    @MainActor
    func testIntroductionIsUnchanged() {
        // Exactly what earlier versions of Orbit sent, without the length.
        // Built in steps: Xcode 16 gives up on one long expression.
        var expected: [UInt8] = [0x0a, 35, 0x08, 0xee, 0x04, 0x12, 30]
        expected += [0x0a, 6]
        expected += Array("iPhone".utf8)
        expected += [0x12, 5]
        expected += Array("Orbit".utf8)
        expected += [0x18, 1, 0x22, 1]
        expected += Array("7".utf8)
        expected += [0x2a, 3]
        expected += Array("a.b".utf8)
        expected += [0x32, 3]
        expected += Array("1.0".utf8)

        XCTAssertEqual(
            AndroidTVRemoteSession.introduction(package: "a.b", build: "7"),
            expected
        )
    }

    func testPairingCodeUsesThePhoneThenTheTV() throws {
        func key() throws -> (SecKey, Data) {
            let secret = try XCTUnwrap(SecKeyCreateRandomKey([
                kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: 2048
            ] as CFDictionary, nil))
            let key = try XCTUnwrap(SecKeyCopyPublicKey(secret))
            let data = try XCTUnwrap(SecKeyCopyExternalRepresentation(key, nil) as Data?)
            return (key, data.subdata(in: 9..<265) + data.suffix(3))
        }
        let (phone, phoneNumbers) = try key()
        let (tv, tvNumbers) = try key()
        let expected = Array(SHA256.hash(data: phoneNumbers + tvNumbers + Data([0xab, 0xcd])))
        let code = String(format: "%02XABCD", expected[0])

        XCTAssertEqual(try AndroidTVPairingCode.secret(code: code, phone: phone, tv: tv), expected)
        for wrong in [String(format: "%02XABCD", expected[0] ^ 1), "12345", "ZZABCD", ""] {
            XCTAssertThrowsError(try AndroidTVPairingCode.secret(code: wrong, phone: phone, tv: tv))
        }
    }
}

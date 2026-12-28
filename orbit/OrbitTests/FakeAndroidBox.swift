import CryptoKit
import Network
import Security
import XCTest
// The interface tests run beside the app, not inside it, and bring the one
// file they need along.
#if !ORBIT_UI_TESTS
@testable import Orbit
#endif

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
    private var host: NWEndpoint.Host = "127.0.0.1"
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

    /// The identity Orbit gives this box, worked out apart from Orbit's code.
    var deviceID: String {
        get throws {
            let key = try AndroidTVIdentityProvider.publicKey(from: identity)
            let data = try XCTUnwrap(SecKeyCopyExternalRepresentation(key, nil) as Data?)
            return "androidtv-" + SHA256.hash(data: data).prefix(16).map { String(format: "%02x", $0) }.joined()
        }
    }

    func start(on host: NWEndpoint.Host = "127.0.0.1", remotePort: UInt16 = 0, pairingPort: UInt16 = 0) async throws {
        self.host = host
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
        parameters.requiredLocalEndpoint = .hostPort(host: host, port: NWEndpoint.Port(rawValue: port) ?? .any)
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

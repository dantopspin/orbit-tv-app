import CryptoKit
import Foundation
@preconcurrency import Network
import Security

// Orbit's own connection to Android TV Remote Service v2. Generic boxes leave
// out fields, skip status reports and split replies in their own way, so every
// message is framed and read by field number, never by position.

/// Why a connection ended, in terms the adapter can act on.
enum AndroidTVLinkError: Error, Equatable {
    /// The TV doesn't accept Orbit's certificate, so it has to be paired.
    case notPaired
    /// The TV hung up. Before its first message this can also mean "not paired".
    case closed(beforeFirstMessage: Bool)
    case unreachable
    /// A device is on at this address, but its remote service isn't running.
    case serviceNotRunning
    case noAnswer
    case wrongCode
    case pairingRefused
    case unsupportedKey
}

/// Reads one protobuf message by field number.
struct AndroidTVMessage {
    private let fields: [AndroidTVAppLinkCodec.Field]

    init?(_ bytes: [UInt8]) {
        guard let fields = AndroidTVAppLinkCodec.fields(bytes) else { return nil }
        self.fields = fields
    }

    func number(_ field: Int) -> Int? {
        fields.first { $0.number == field && $0.scalar != nil }?.scalar
    }

    func bytes(_ field: Int) -> [UInt8]? {
        fields.first { $0.number == field && $0.scalar == nil }?.bytes
    }

    func has(_ field: Int) -> Bool { bytes(field) != nil }
}

/// Writes the few message shapes Orbit sends.
enum AndroidTVWire {
    static func number(_ field: UInt, _ value: UInt) -> [UInt8] {
        AndroidTVAppLinkCodec.encodeVarint(field << 3) + AndroidTVAppLinkCodec.encodeVarint(value)
    }

    static func bytes(_ field: UInt, _ value: [UInt8]) -> [UInt8] {
        AndroidTVAppLinkCodec.encodeVarint(field << 3 | 2)
            + AndroidTVAppLinkCodec.encodeVarint(UInt(value.count)) + value
    }

    static func text(_ field: UInt, _ value: String) -> [UInt8] {
        bytes(field, Array(value.utf8))
    }
}

/// Cuts a byte stream into messages, however the TV splits or joins them.
struct AndroidTVFrameReader {
    private static let largestMessage = 65_536
    private var buffer: [UInt8] = []

    /// Returns nil when the stream isn't this protocol.
    mutating func append(_ data: Data) -> [[UInt8]]? {
        buffer.append(contentsOf: data)
        var messages: [[UInt8]] = []
        var start = 0

        reading: while start < buffer.count {
            switch AndroidTVAppLinkCodec.varint(buffer, at: start) {
            case .invalid: return nil
            case .incomplete: break reading
            case .value(let count, let body):
                guard count <= Self.largestMessage else { return nil }
                guard count <= buffer.count - body else { break reading }
                messages.append(Array(buffer[body..<body + count]))
                start = body + count
            }
        }

        buffer.removeFirst(start)
        return messages
    }
}

/// One TLS connection: whole messages in, whole messages out.
@MainActor
final class AndroidTVLink {
    var onReady: (() -> Void)?
    var onMessage: ((AndroidTVMessage) -> Void)?
    /// The raw stream, for observers that do their own framing.
    var onBytes: ((Data) -> Void)?
    /// Called once, and never after `close()`.
    var onClose: ((AndroidTVLinkError) -> Void)?

    /// Writes one message. Tests stand in for it.
    typealias Writer = @MainActor @Sendable (NWConnection, Data, @escaping @Sendable (NWError?) -> Void) -> Void
    nonisolated static let longestWrite: TimeInterval = 4

    private let connection: NWConnection
    private let write: Writer
    private let writeLimit: TimeInterval
    private var unfinished: [UUID: AdapterCallbackGate<Void>] = [:]
    private var reader = AndroidTVFrameReader()
    private var heardFromTV = false
    private var isOpen = false
    private(set) var isFinished = false

    init(
        host: String, port: UInt16, identity: SecIdentity,
        serverKey: AndroidTVServerKeyBox, timeout: Int,
        writeLimit: TimeInterval = AndroidTVLink.longestWrite,
        write: Writer? = nil
    ) throws {
        self.write = write ?? { $0.send(content: $1, completion: .contentProcessed($2)) }
        self.writeLimit = writeLimit
        guard let port = NWEndpoint.Port(rawValue: port),
              let phoneIdentity = sec_identity_create(identity) else {
            throw AndroidTVLinkError.unreachable
        }

        let tls = NWProtocolTLS.Options()
        // TVs use self-signed certificates. The key is recorded here, and the
        // adapter checks it against the saved TV before trusting the session.
        sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, trust, complete in
            if let key = SecTrustCopyKey(sec_trust_copy_ref(trust).takeRetainedValue()) {
                serverKey.set(key)
            }
            complete(true)
        }, .main)
        sec_protocol_options_set_challenge_block(tls.securityProtocolOptions, { _, complete in
            complete(phoneIdentity)
        }, .main)

        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = timeout
        // Remote keys are tiny. Never hold one back to fill a packet.
        tcp.noDelay = true
        connection = NWConnection(
            host: NWEndpoint.Host(host), port: port,
            using: NWParameters(tls: tls, tcp: tcp)
        )
    }

    func open() {
        connection.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated { self?.connectionChanged(state) }
        }
        connection.start(queue: .main)
    }

    /// Returns once the message is on its way to the TV. That it arrived, or
    /// did anything, is more than this protocol says.
    func send(_ message: [UInt8]) async throws {
        guard !isFinished else { throw AndroidTVLinkError.closed(beforeFirstMessage: false) }
        let id = UUID(), gate = AdapterCallbackGate<Void>()
        unfinished[id] = gate
        defer { unfinished[id] = nil }
        do {
            try await gate.wait {
                gate.fail(after: writeLimit, with: AndroidTVLinkError.noAnswer)
                post(message) { gate.succeed(()) }
            }
        } catch AndroidTVLinkError.noAnswer {
            // It may still be waiting inside the phone. Only hanging up keeps
            // it from reaching the TV much later.
            finish(nil)
            throw AndroidTVLinkError.closed(beforeFirstMessage: false)
        }
    }

    /// For the conversation behind the scenes. A failure ends the connection,
    /// which is reported anyway.
    func post(_ message: [UInt8], whenWritten: @escaping @MainActor @Sendable () -> Void = {}) {
        guard !isFinished else { return }

        write(connection, AndroidTVAppLinkCodec.frame(Data(message))) { [weak self] error in
            MainActor.assumeIsolated {
                if let error { self?.finish(error) } else { whenWritten() }
            }
        }
    }

    func close() {
        isFinished = true
        onReady = nil
        onMessage = nil
        onBytes = nil
        onClose = nil
        connection.stateUpdateHandler = nil
        connection.cancel()
        unfinished.values.forEach { $0.fail(AndroidTVLinkError.closed(beforeFirstMessage: false)) }
        unfinished = [:]
    }

    private func connectionChanged(_ state: NWConnection.State) {
        switch state {
        case .ready:
            isOpen = true
            onReady?()
            receive()
        case .waiting(let error), .failed(let error):
            finish(error)
        case .cancelled:
            finish(nil)
        default:
            break
        }
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            MainActor.assumeIsolated {
                self?.received(data, isComplete: isComplete, error: error)
            }
        }
    }

    private func received(_ data: Data?, isComplete: Bool, error: NWError?) {
        guard !isFinished else { return }

        if let data, !data.isEmpty {
            onBytes?(data)
            guard let messages = reader.append(data) else { return finish(nil) }

            for message in messages {
                heardFromTV = true
                // A message Orbit can't read is not a reason to hang up.
                guard let message = AndroidTVMessage(message) else { continue }
                onMessage?(message)
                guard !isFinished else { return }
            }
        }

        if let error { return finish(error) }
        if isComplete { return finish(nil) }
        receive()
    }

    private func finish(_ error: NWError?) {
        guard !isFinished else { return }
        let report = onClose
        let reason: AndroidTVLinkError

        // TLS 1.3 refuses a certificate after the connection looks open, so
        // the refusal can arrive here as well as during the handshake.
        if case .tls = error, !heardFromTV {
            reason = .notPaired
        } else if isOpen {
            reason = .closed(beforeFirstMessage: !heardFromTV)
        } else if case .posix(.ECONNREFUSED) = error {
            reason = .serviceNotRunning
        } else {
            reason = .unreachable
        }

        close()
        report?(reason)
    }
}

/// Which text field is open on the TV. The TV ignores typing that doesn't
/// carry its latest counters (behavior documented by androidtvremote2).
struct AndroidTVTextField {
    private var app = 0
    private var field = 0
    private var hasApp = false
    private var hasField = false

    mutating func read(_ message: AndroidTVMessage) {
        if let inject = message.bytes(20).flatMap(AndroidTVMessage.init) {
            app = Self.counter(inject.bytes(1))
            field = Self.counter(inject.bytes(2))
            hasApp = app != 0
            hasField = field != 0
        } else if let show = message.bytes(22).flatMap(AndroidTVMessage.init), let status = show.bytes(2) {
            field = Self.counter(status)
            hasField = true
        } else if let edit = message.bytes(21).flatMap(AndroidTVMessage.init) {
            // An echo of an edit. Only useful when nothing better was sent.
            if !hasApp { app = edit.number(1) ?? 0 }
            if !hasField { field = edit.number(2) ?? 0 }
        }
    }

    /// Inserts the text and leaves the cursor behind it.
    func message(typing text: String) -> [UInt8] {
        // Android counts text in UTF-16 units.
        let end = UInt(text.utf16.count)
        let value = AndroidTVWire.number(1, end) + AndroidTVWire.number(2, end) + AndroidTVWire.text(3, text)
        let edit = AndroidTVWire.number(1, 1) + AndroidTVWire.bytes(2, value)
        var body = AndroidTVWire.number(1, UInt(bitPattern: app))
        body += AndroidTVWire.number(2, UInt(bitPattern: field))
        body += AndroidTVWire.bytes(3, edit)
        return AndroidTVWire.bytes(21, body)
    }

    private static func counter(_ bytes: [UInt8]?) -> Int {
        bytes.flatMap(AndroidTVMessage.init)?.number(1) ?? 0
    }
}

/// The remote-control service: introduces Orbit, then carries key presses.
@MainActor
final class AndroidTVRemoteSession {
    /// The features Orbit asks for, as it always has.
    private static let features: UInt = 622
    private static let typingFeature = 4
    /// How long a box may stay silent after it accepted Orbit. Some never
    /// say that they started, but already take key presses.
    private static let startGrace: TimeInterval = 1.5

    /// A TV that sends pings does so every five seconds. Three missing in a
    /// row means that the connection is gone, though nobody closed it.
    static let longestSilence: TimeInterval = 16

    /// The connection ended after it had been established.
    var onDisconnect: (() -> Void)?
    /// The volume, mute or power the TV just reported.
    var onReport: ((TVLiveState) -> Void)?
    private(set) var report = TVLiveState()

    private let link: AndroidTVLink
    private let silence: TimeInterval
    private var lastHeard: TimeInterval = 0
    private var silenceTask: Task<Void, Never>?
    private var wasOn = false
    private let gate = AdapterCallbackGate<Void>()
    private var graceTask: Task<Void, Never>?
    private var isStarted = false
    private var textField = AndroidTVTextField()
    private var voice: AndroidTVVoiceStream?
    private var voiceStart: AdapterCallbackGate<Int>?
    /// The TV was asked to listen, but Orbit stopped waiting for it.
    private var gaveUpOnVoice = false
    /// Whether the TV said that it listens to voice.
    private(set) var canHear = false
    private static let voiceFeature = 8
    /// False only when the TV says that it can't take text.
    private(set) var canType = true

    init(link: AndroidTVLink, silence: TimeInterval = AndroidTVRemoteSession.longestSilence) {
        self.link = link
        self.silence = silence
    }

    func start(timeout: TimeInterval) async throws {
        link.onMessage = { [weak self] in self?.handle($0) }
        link.onClose = { [weak self] error in
            guard let self else { return }
            graceTask?.cancel()
            silenceTask?.cancel()
            endVoice()
            if isStarted { onDisconnect?() } else { gate.fail(error) }
        }

        try await gate.wait {
            gate.fail(after: timeout, with: AndroidTVLinkError.noAnswer)
            link.open()
        }
    }

    var isOpen: Bool { isStarted && !link.isFinished }

    func send(_ message: Data) async throws { try await link.send(Array(message)) }

    func type(_ text: String) async throws { try await link.send(textField.message(typing: text)) }

    /// Asks the TV to listen, like the search key on its own remote.
    func startVoice(timeout: TimeInterval = 2) async throws -> AndroidTVVoiceStream {
        guard isStarted, canHear else { throw TVControlError.unsupported }
        guard voiceStart == nil, voice?.isOpen != true else {
            throw TVControlError.rejected(status: nil, message: "Your TV is already listening.")
        }
        let gate = AdapterCallbackGate<Int>()
        voiceStart = gate
        gaveUpOnVoice = true
        defer { voiceStart = nil }
        let searchKey = AndroidTVWire.bytes(10, AndroidTVWire.number(1, 84) + AndroidTVWire.number(2, 3))
        let id = try await gate.wait { [link] in
            gate.fail(after: timeout, with: AndroidTVLinkError.noAnswer)
            link.post(searchKey)
        }
        gaveUpOnVoice = false
        let session = AndroidTVWire.number(1, UInt(bitPattern: id))
        link.post(AndroidTVWire.bytes(30, session))
        let stream = AndroidTVVoiceStream { [link] piece in
            link.post(AndroidTVWire.bytes(31, session + AndroidTVWire.bytes(2, Array(piece))))
        } end: { [link] in
            link.post(AndroidTVWire.bytes(32, session))
        }
        voice = stream
        return stream
    }

    private func endVoice() {
        voice?.lost()
        voice = nil
        voiceStart?.fail(AndroidTVLinkError.closed(beforeFirstMessage: false))
    }

    func close() {
        graceTask?.cancel()
        silenceTask?.cancel()
        endVoice()
        onDisconnect = nil
        onReport = nil
        link.close()
        gate.fail(CancellationError())
    }

    private func handle(_ message: AndroidTVMessage) {
        textField.read(message)
        lastHeard = ProcessInfo.processInfo.systemUptime

        if let ping = message.bytes(8) {
            watchForSilence()
            let value = AndroidTVMessage(ping)?.number(1) ?? 0
            link.post(AndroidTVWire.bytes(9, AndroidTVWire.number(1, UInt(bitPattern: value))))
        } else if let introduction = message.bytes(1) {
            if let offered = AndroidTVMessage(introduction)?.number(1) {
                canType = offered & Self.typingFeature != 0
                canHear = offered & Self.voiceFeature != 0
            }
            link.post(Self.introduction)
        } else if message.has(2) {
            link.post(AndroidTVWire.bytes(2, AndroidTVWire.number(1, Self.features)))
            graceTask?.cancel()
            graceTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(Self.startGrace * 1_000_000_000))
                if !Task.isCancelled { self?.finishStarting() }
            }
        } else if let start = message.bytes(40) {
            readPower(start)
            finishStarting()
        } else if let volume = message.bytes(50) {
            readVolume(volume)
        } else if let begin = message.bytes(30) {
            // Only an answer to Orbit's own question. A TV can't start this.
            let id = AndroidTVMessage(begin)?.number(1) ?? 0
            if let voiceStart {
                voiceStart.succeed(id)
            } else if gaveUpOnVoice {
                gaveUpOnVoice = false
                link.post(AndroidTVWire.bytes(32, AndroidTVWire.number(1, UInt(bitPattern: id))))
            }
        } else if message.has(32) {
            voice?.lost()
        }
    }

    /// Only counts as off after the TV also said it was on. Some boxes never
    /// say so, and Orbit must not call those off while they work.
    private func readPower(_ bytes: [UInt8]) {
        guard let message = AndroidTVMessage(bytes) else { return }
        let isOn = (message.number(1) ?? 0) != 0
        guard isOn || wasOn else { return }
        wasOn = true
        update { $0.powerState = isOn ? .connected : .off }
    }

    /// Zero is left out of these messages. Without a highest level the box
    /// has no volume of its own.
    private func readVolume(_ bytes: [UInt8]) {
        guard let message = AndroidTVMessage(bytes),
              let highest = message.number(6), (1...1000).contains(highest) else { return }
        let level = message.number(7) ?? 0
        guard (0...highest).contains(level) else { return }
        update {
            $0.volume = level
            $0.muted = (message.number(8) ?? 0) != 0
        }
    }

    private func update(_ change: (inout TVLiveState) -> Void) {
        var next = report
        change(&next)
        guard next != report else { return }
        report = next
        onReport?(next)
    }

    /// Starts with the first ping, so TVs that send none are left alone.
    private func watchForSilence() {
        guard silenceTask == nil else { return }
        silenceTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let left = self.map({ $0.lastHeard + $0.silence - ProcessInfo.processInfo.systemUptime }) else { return }
                if left <= 0 {
                    self?.endAfterSilence()
                    return
                }
                try? await Task.sleep(nanoseconds: UInt64(left * 1_000_000_000) + 1_000_000)
            }
        }
    }

    private func endAfterSilence() {
        let notify = onDisconnect
        close()
        if isStarted { notify?() }
    }

    private func finishStarting() {
        guard !isStarted else { return }
        graceTask?.cancel()
        isStarted = true
        gate.succeed(())
    }

    private static var introduction: [UInt8] {
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return introduction(package: Bundle.main.bundleIdentifier ?? "Orbit", build: build)
    }

    static func introduction(package: String, build: String) -> [UInt8] {
        AndroidTVWire.bytes(1, AndroidTVWire.number(1, features) + AndroidTVWire.bytes(2,
            AndroidTVWire.text(1, "iPhone")
                + AndroidTVWire.text(2, "Orbit")
                + AndroidTVWire.number(3, 1)
                + AndroidTVWire.text(4, build)
                + AndroidTVWire.text(5, package)
                + AndroidTVWire.text(6, "1.0")))
    }
}

/// The pairing service: asks the TV to show a code, then proves Orbit read it.
@MainActor
final class AndroidTVPairingSession {
    private static let accepted = 200

    private let link: AndroidTVLink
    private let phoneKey: SecKey
    private let serverKey: AndroidTVServerKeyBox
    private var gate = AdapterCallbackGate<Void>()
    private var ending: AndroidTVLinkError?

    init(link: AndroidTVLink, phoneKey: SecKey, serverKey: AndroidTVServerKeyBox) {
        self.link = link
        self.phoneKey = phoneKey
        self.serverKey = serverKey
    }

    /// Returns once the TV shows its code.
    func start(timeout: TimeInterval) async throws {
        link.onReady = { [weak self] in
            self?.send(10, AndroidTVWire.text(1, "atvremote") + AndroidTVWire.text(2, "Orbit"))
        }
        link.onMessage = { [weak self] in self?.handle($0) }
        link.onClose = { [weak self] error in
            self?.ending = error
            self?.gate.fail(error)
        }

        let gate = gate
        try await gate.wait {
            gate.fail(after: timeout, with: AndroidTVLinkError.noAnswer)
            link.open()
        }
    }

    func submit(code: String, timeout: TimeInterval) async throws {
        if let ending { throw ending }
        guard let serverKey = serverKey.get() else { throw AndroidTVLinkError.pairingRefused }
        let secret = try AndroidTVPairingCode.secret(code: code, phone: phoneKey, tv: serverKey)

        let gate = AdapterCallbackGate<Void>()
        self.gate = gate
        try await gate.wait {
            gate.fail(after: timeout, with: AndroidTVLinkError.noAnswer)
            send(40, AndroidTVWire.bytes(1, secret))
        }
    }

    func close() {
        link.close()
        ending = ending ?? .closed(beforeFirstMessage: false)
        gate.fail(CancellationError())
    }

    private func send(_ field: UInt, _ body: [UInt8]) {
        link.post(AndroidTVWire.number(1, 2) + AndroidTVWire.number(2, UInt(Self.accepted))
            + AndroidTVWire.bytes(field, body))
    }

    private func handle(_ message: AndroidTVMessage) {
        guard message.number(2) == Self.accepted else {
            return gate.fail(message.number(2) == 402
                ? AndroidTVLinkError.wrongCode : AndroidTVLinkError.pairingRefused)
        }

        // Six hexadecimal characters, typed on the phone.
        let encoding = AndroidTVWire.number(1, 3) + AndroidTVWire.number(2, 6)

        if message.has(11) {
            send(20, AndroidTVWire.bytes(1, encoding) + AndroidTVWire.number(3, 1))
        } else if message.has(20) {
            send(30, AndroidTVWire.bytes(1, encoding) + AndroidTVWire.number(2, 1))
        } else if message.has(31) || message.has(41) {
            gate.succeed(())
        }
    }
}

/// The proof both sides compute from their two keys and the code on the TV.
enum AndroidTVPairingCode {
    static func secret(code: String, phone: SecKey, tv: SecKey) throws -> [UInt8] {
        let digits = Array(code.utf8)
        let bytes = stride(from: 0, to: digits.count - 1, by: 2).compactMap {
            UInt8(String(decoding: digits[$0...$0 + 1], as: UTF8.self), radix: 16)
        }
        guard digits.count == 6, bytes.count == 3 else { throw AndroidTVLinkError.wrongCode }

        var hash = SHA256()
        for key in [phone, tv] {
            for number in try numbers(in: key) { hash.update(data: Data(number)) }
        }
        hash.update(data: Data(bytes.dropFirst()))
        let secret = Array(hash.finalize())

        // The code's first byte repeats the secret's, which catches a typo.
        guard secret.first == bytes[0] else { throw AndroidTVLinkError.wrongCode }
        return secret
    }

    /// The modulus and exponent of an RSA key of any size.
    private static func numbers(in key: SecKey) throws -> [[UInt8]] {
        let attributes = SecKeyCopyAttributes(key) as? [String: Any]
        guard attributes?[kSecAttrKeyType as String] as? String == kSecAttrKeyTypeRSA as String,
              let data = SecKeyCopyExternalRepresentation(key, nil) as Data?,
              let sequence = values(in: Array(data), tag: 0x30)?.first,
              let numbers = values(in: sequence, tag: 0x02), numbers.count == 2 else {
            throw AndroidTVLinkError.unsupportedKey
        }
        return numbers.map { Array($0.drop { $0 == 0 }) }
    }

    private static func values(in der: [UInt8], tag: UInt8) -> [[UInt8]]? {
        var result: [[UInt8]] = []
        var index = 0

        while index < der.count {
            guard der[index] == tag, index + 1 < der.count else { return nil }
            var length = Int(der[index + 1])
            index += 2

            if length >= 0x80 {
                let size = length - 0x80
                guard (1...4).contains(size), index + size <= der.count else { return nil }
                length = der[index..<index + size].reduce(0) { $0 << 8 | Int($1) }
                index += size
            }

            guard length <= der.count - index else { return nil }
            result.append(Array(der[index..<index + length]))
            index += length
        }
        return result
    }
}

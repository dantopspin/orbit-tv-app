import Foundation
import Security
import CryptoKit
@preconcurrency import Network
@preconcurrency import AndroidTVRemoteControl

@MainActor
final class AndroidTVAdapter: TVControlling {
    private(set) var device: TVDevice
    var onStage: ((TVConnectionStage) -> Void)?
    private let expectedIdentity: String?
    private let ports: AndroidTVPorts
    private let silence: TimeInterval

    private var serverKeyBox = AndroidTVServerKeyBox()
    private let eventEmitter = TVAdapterEventEmitter()

    var events: AsyncStream<TVAdapterEvent> {
        eventEmitter.stream
    }

    var liveState: TVLiveState { remote?.report ?? TVLiveState() }
    var isOpen: Bool { remote?.isOpen == true }

    private var pairing: AndroidTVPairingSession?
    private var remote: AndroidTVRemoteSession?
    private var pairingExpiryTask: Task<Void, Never>?
    private var remoteGeneration = 0
    private var pressed = NativePressLedger()
    private var appLinkObserver: AndroidTVAppLinkObserver?
    private var launchCheck: (token: UUID, observer: AndroidTVAppLinkObserver, generation: Int)?
    private var lifecycleGeneration = 0

    init(
        device: TVDevice, expectedIdentity: String? = nil,
        ports: AndroidTVPorts = AndroidTVPorts(),
        silence: TimeInterval = AndroidTVRemoteSession.longestSilence
    ) {
        self.device = device
        self.expectedIdentity = expectedIdentity
        self.ports = ports
        self.silence = silence
    }

    func identifyForSelection() async throws -> TVDevice {
        defer { closeRemote() }
        do {
            try await connectRemote()
        } catch {
            try Task.checkCancellation()
            // Even a rejected TLS attempt can present the server key.
            // Never return the input ID as if it had been observed.
            guard let identity = observedServerIdentity() else { throw error }
            try acceptObservedIdentity(identity)
        }
        guard observedServerIdentity() != nil else { throw TVControlError.invalidResponse }
        return device
    }

    func connect() async throws -> TVConnectionInfo {
        await disconnect()
        try Task.checkCancellation()
        let generation = lifecycleGeneration
        // The marker is only Orbit's own note. The TV really trusts the
        // phone's certificate, so Orbit always tries that before asking for a
        // code: a TV that knows it connects without one.
        let wasPaired = hasPairingMarker

        do {
            do {
                try await openRemote()
            } catch AndroidTVLinkError.closed(beforeFirstMessage: true) where wasPaired {
                // A paired TV that is restarting hangs up too. Ask once more
                // before believing that it removed Orbit.
                try await Task.sleep(nanoseconds: 1_000_000_000)
                try await openRemote()
            }

            if !wasPaired {
                try? PairingCredentialStore.save(
                    AndroidTVPairingMarker(), platform: .androidTV, deviceID: device.id
                )
            }
            return connectedInfo()
        } catch let error as AndroidTVLinkError {
            guard lifecycleGeneration == generation else { throw CancellationError() }
            try Task.checkCancellation()
            if error == .serviceNotRunning { onStage?(.network) }
            if let seen = observedServerIdentity() {
                onStage?(.network)
                if expectedIdentity == nil || seen == expectedIdentity { onStage?(.identity) }
            }

            // Certified TVs refuse the certificate. Generic boxes may just
            // hang up or stay silent, so an unpaired TV gets the benefit of
            // the doubt as long as its pairing service answers.
            let refused = error == .notPaired || error == .closed(beforeFirstMessage: true)
            guard refused || !wasPaired else { throw Self.controlError(for: error) }

            // A TV that just refused is there, so a slow answer is not a no:
            // giving up early hides the code from a new user.
            let canPair = await LocalTCPProbe.isReachable(
                host: ports.host ?? device.host, port: ports.pairing, timeout: refused ? 4.0 : 1.0
            )
            guard lifecycleGeneration == generation else { throw CancellationError() }
            try Task.checkCancellation()

            guard canPair else {
                throw refused && wasPaired
                    ? TVControlError.transport("Android TV rejected the saved pairing identity, but its pairing service is not reachable yet. Make sure the TV is awake and try again.")
                    : Self.controlError(for: error)
            }

            // Never ask a different TV at a saved address to show a code.
            if let expectedIdentity, observedServerIdentity() != expectedIdentity {
                throw TVControlError.otherDevice
            }

            if wasPaired {
                PairingCredentialStore.remove(platform: .androidTV, deviceID: device.id)
                if expectedIdentity != nil {
                    throw TVControlError.permissionDenied("Android TV no longer recognizes Orbit. Tap Reconnect to pair it again.")
                }
            }
        }

        let requirement = try await pairingRequirement()

        return TVConnectionInfo(
            state: .connecting,
            capabilities: capabilities,
            pairingRequirement: requirement
        )
    }

    func disconnect() async {
        lifecycleGeneration += 1
        pairingExpiryTask?.cancel()
        pairingExpiryTask = nil
        pairing?.close()
        pairing = nil

        remoteGeneration += 1
        let oldRemote = remote
        remote = nil
        appLinkObserver = nil
        oldRemote?.onDisconnect = nil
        let held = pressed.drain()
        if let oldRemote {
            var letGo = false
            for command in held {
                guard let key = try? Self.key(for: command) else { continue }
                if (try? await oldRemote.send(KeyPress(key, .END_LONG).data)) != nil { letGo = true }
            }
            // Keys are sent without an acknowledgement. Give a release that
            // left the phone's queue a short opportunity to arrive.
            if letGo { try? await Task.sleep(nanoseconds: 80_000_000) }
            oldRemote.close()
        }
    }

    func pairingRequirement() async throws -> TVPairingRequirement {
        try Task.checkCancellation()

        let requirement = TVPairingRequirement.pin(
            length: 6,
            message: "Enter the 6-character code shown on your TV."
        )
        if pairing != nil { return requirement }

        serverKeyBox = AndroidTVServerKeyBox()
        let identity = try AndroidTVIdentityProvider.loadOrCreateIdentity()
        let session = AndroidTVPairingSession(
            link: try AndroidTVLink(
                host: ports.host ?? device.host, port: ports.pairing, identity: identity,
                serverKey: serverKeyBox, timeout: 10
            ),
            phoneKey: try AndroidTVIdentityProvider.publicKey(from: identity),
            serverKey: serverKeyBox
        )
        pairing = session

        do {
            try await session.start(timeout: 12)
            try Task.checkCancellation()
            guard pairing === session else { throw CancellationError() }
            if let expectedIdentity, observedServerIdentity() != expectedIdentity {
                throw TVControlError.otherDevice
            }
            schedulePairingExpiry()
            return requirement
        } catch {
            session.close()
            if pairing === session { pairing = nil }

            guard let linkError = error as? AndroidTVLinkError else { throw error }
            throw linkError == .noAnswer
                ? TVControlError.transport("Android TV did not start pairing in time. Make sure it is awake and on the same Wi-Fi network.")
                : TVControlError.permissionDenied(Self.userMessage(for: linkError))
        }
    }

    func pair(using response: TVPairingResponse) async throws {
        guard case .pin(let rawCode) = response else {
            throw TVControlError.permissionDenied(
                "Enter the code shown on your TV."
            )
        }

        let code = rawCode
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()

        guard code.utf8.count == 6,
              code.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) }) else {
            throw TVControlError.permissionDenied(
                "The Android TV code must contain 6 hexadecimal characters."
            )
        }

        guard let session = pairing else {
            throw TVControlError.permissionDenied(
                "Pairing expired. Start connecting to the TV again."
            )
        }

        pairingExpiryTask?.cancel()
        pairingExpiryTask = nil

        do {
            try await session.submit(code: code, timeout: 12)
            try Task.checkCancellation()
            guard pairing === session else { throw CancellationError() }
        } catch {
            let wasCurrent = pairing === session
            session.close()
            if wasCurrent { pairing = nil }
            guard wasCurrent, !Task.isCancelled else { throw CancellationError() }

            guard let linkError = error as? AndroidTVLinkError else { throw error }
            // The TV's session ends with a rejected code, so a new one is shown.
            if linkError != .unsupportedKey, (try? await pairingRequirement()) != nil {
                throw TVControlError.permissionDenied(
                    "That code was not accepted. A new code is shown on your TV — enter the new code to try again."
                )
            }
            throw TVControlError.permissionDenied(
                linkError == .noAnswer
                    ? "Android TV did not confirm the pairing code in time. Start pairing again."
                    : Self.userMessage(for: linkError)
            )
        }

        session.close()
        pairing = nil

        try await connectRemote()
        try PairingCredentialStore.save(
            AndroidTVPairingMarker(),
            platform: .androidTV,
            deviceID: device.id
        )
    }

    func send(_ command: RemoteCommand) async throws {
        try await transmit(KeyPress(try Self.key(for: command), .SHORT).data)
    }

    /// Fails when the connection is gone, so nothing counts as sent that
    /// never left. A message that failed half-way is never sent again.
    private func transmit(_ message: Data) async throws {
        try await transmit { try await $0.send(message) }
    }

    private func transmit(_ work: (AndroidTVRemoteSession) async throws -> Void) async throws {
        guard let remote else { throw TVControlError.unreachable }
        do { try await work(remote) } catch let error as AndroidTVLinkError { throw Self.controlError(for: error) }
    }

    func beginPress(_ command: RemoteCommand) async throws {
        guard remote != nil else { throw TVControlError.unreachable }
        let key = try Self.key(for: command)
        guard pressed.begin(command) else { return }
        try await transmit(KeyPress(key, .START_LONG).data)
    }

    func endPress(_ command: RemoteCommand) async throws {
        guard pressed.contains(command) else { return }
        // Stays on record until it left, so disconnecting tries once more.
        let session = remote
        try await transmit(KeyPress(try Self.key(for: command), .END_LONG).data)
        if remote === session { pressed.released(command) }
    }

    func send(text: String) async throws {
        guard !text.isEmpty else { return }
        guard let remote else { throw TVControlError.unreachable }
        guard remote.canType else { throw TVControlError.unsupported }
        try await transmit { try await $0.type(text) }
    }

    func apps() async throws -> [TVApp] {
        guard remote != nil else { throw TVControlError.unreachable }
        return AndroidTVAppShortcuts.available
    }

    func inputs() async throws -> [TVInput] {
        [
            TVInput(id: "source", name: "Source"),
            TVInput(id: "hdmi1", name: "HDMI 1"),
            TVInput(id: "hdmi2", name: "HDMI 2"),
            TVInput(id: "hdmi3", name: "HDMI 3"),
            TVInput(id: "hdmi4", name: "HDMI 4")
        ]
    }

    func launch(app: TVApp) async throws {
        guard remote != nil, let observer = appLinkObserver else {
            throw TVControlError.unreachable
        }
        guard let link = AndroidTVAppShortcuts.link(for: app.id) else {
            throw TVControlError.unsupported
        }
        let token = observer.begin(link: link)
        launchCheck = (token, observer, remoteGeneration)
        // DeepLink is already provided by the pinned MIT package. Only
        // allowlisted ASCII HTTPS URLs are used, not arbitrary intents.
        do {
            try await transmit(DeepLink(link).data)
        } catch {
            observer.finish(token: token)
            launchCheck = nil
            throw error
        }
    }

    /// The protocol does not affirm that an app opened. Observe explicit
    /// correlated rejections briefly, but never claim an install check.
    func confirmLaunch() async throws {
        guard let (token, observer, generation) = launchCheck else { return }
        launchCheck = nil
        defer { observer.finish(token: token) }

        try await Task.sleep(nanoseconds: 900_000_000)
        guard remoteGeneration == generation, remote != nil else { throw CancellationError() }
        if observer.disconnected { throw TVControlError.unreachable }
        if observer.rejected(token: token) {
            throw TVControlError.rejected(status: nil,
                message: "The TV rejected this app shortcut. Make sure the app is installed and supports opening links.")
        }
    }

    func select(input: TVInput) async throws {
        guard remote != nil else {
            throw TVControlError.unreachable
        }

        let key: Key

        switch input.id {
        case "source":
            key = .KEYCODE_TV_INPUT
        case "hdmi1":
            key = .KEYCODE_TV_INPUT_HDMI_1
        case "hdmi2":
            key = .KEYCODE_TV_INPUT_HDMI_2
        case "hdmi3":
            key = .KEYCODE_TV_INPUT_HDMI_3
        case "hdmi4":
            key = .KEYCODE_TV_INPUT_HDMI_4
        default:
            throw TVControlError.unsupported
        }

        try await transmit(KeyPress(key).data)
    }

    /// Starts listening only when asked. See AndroidTVVoice.swift.
    func startVoice() async throws -> AndroidTVVoiceStream {
        guard let remote else { throw TVControlError.unreachable }
        do {
            return try await remote.startVoice()
        } catch let error as AndroidTVLinkError {
            if error == .noAnswer {
                throw TVControlError.rejected(status: nil, message: "Your TV didn’t start listening. Try again.")
            }
            throw Self.controlError(for: error)
        }
    }

    private var capabilities: Set<TVCapability> {
        let typing: Set<TVCapability> = remote?.canType == false ? [] : [.keyboard]
        return typing.union([
            .directionalNavigation,
            .nativePressRelease,
            .appShortcuts,
            .touchpad,
            .power,
            .volume,
            .mute,
            .inputSelection,
            .playback,
            .channels,
            .appLaunching
        ])
    }

    private var hasPairingMarker: Bool { Self.hasStoredPairing(for: device) }

    static func hasStoredPairing(for device: TVDevice) -> Bool {
        (try? PairingCredentialStore.load(
            AndroidTVPairingMarker.self,
            platform: .androidTV,
            deviceID: device.id
        )) != nil
    }

    private func connectedInfo() -> TVConnectionInfo {
        TVConnectionInfo(
            state: .connected,
            capabilities: capabilities,
            pairingRequirement: .none
        )
    }

    private func closeRemote() {
        remoteGeneration += 1
        remote?.close()
        remote = nil
        appLinkObserver = nil
    }

    private func connectRemote() async throws {
        do {
            try await openRemote()
        } catch let error as AndroidTVLinkError {
            throw Self.controlError(for: error)
        }
    }

    /// Throws `AndroidTVLinkError` when the TV didn't let Orbit in, so the
    /// caller can decide whether pairing would help.
    private func openRemote() async throws {
        try Task.checkCancellation()
        closeRemote()
        let generation = remoteGeneration
        serverKeyBox = AndroidTVServerKeyBox()

        let link = try AndroidTVLink(
            host: ports.host ?? device.host, port: ports.remote,
            identity: try AndroidTVIdentityProvider.loadOrCreateIdentity(),
            serverKey: serverKeyBox, timeout: 6,
            writeLimit: ports.writeLimit, write: ports.write
        )
        let session = AndroidTVRemoteSession(link: link, silence: silence)
        let observer = AndroidTVAppLinkObserver()
        link.onBytes = { observer.receive($0) }
        remote = session
        appLinkObserver = observer

        do {
            try await session.start(timeout: 8)
            try Task.checkCancellation()
            guard remoteGeneration == generation, remote === session else { throw CancellationError() }
            guard let identity = observedServerIdentity() else { throw TVControlError.invalidResponse }
            try acceptObservedIdentity(identity)
        } catch {
            session.close()
            if remote === session {
                remote = nil
                appLinkObserver = nil
            }

            try Task.checkCancellation()
            if let expectedIdentity, let observed = observedServerIdentity(), observed != expectedIdentity {
                throw TVControlError.otherDevice
            }
            throw error
        }

        device.capabilities = capabilities
        session.onReport = { [weak self, weak session] state in
            guard let self, let session, self.remote === session else { return }
            self.eventEmitter.yield(.liveStateChanged(state))
        }
        session.onDisconnect = { [weak self, weak session] in
            observer.markDisconnected()
            guard let self, let session,
                  self.remoteGeneration == generation, self.remote === session else { return }
            self.eventEmitter.yield(.disconnected(
                message: "Connection to the TV was lost. Orbit will keep trying to reconnect."
            ))
        }
        // It can end between the TV's last word and here, with nobody listening.
        guard session.isOpen else {
            closeRemote()
            throw AndroidTVLinkError.closed(beforeFirstMessage: false)
        }
    }

    #if DEBUG
    /// Explicit research hook only; never used during discovery, pairing,
    /// or automatic reconnect. No credential or device-store changes.
    func makeSonySupplement() -> SonyBraviaSupplement? {
        guard remote != nil, let observer = appLinkObserver,
              !observer.disconnected, observedServerIdentity() == device.id else { return nil }
        let generation = remoteGeneration
        let identity = device.id
        return SonyBraviaSupplement(device: device) { [weak self, weak observer] in
            guard let self, let observer, !observer.disconnected else { return false }
            return self.remoteGeneration == generation && self.remote != nil &&
                self.device.id == identity && self.observedServerIdentity() == identity
        }
    }
    #endif

    private func observedServerIdentity() -> String? {
        guard let key = serverKeyBox.get(),
              let keyData = SecKeyCopyExternalRepresentation(key, nil) as Data? else { return nil }
        let fingerprint = SHA256.hash(data: keyData).prefix(16)
            .map { String(format: "%02x", $0) }.joined()
        return "androidtv-\(fingerprint)"
    }

    private func acceptObservedIdentity(_ identity: String) throws {
        if let expectedIdentity, identity != expectedIdentity {
            throw TVControlError.otherDevice
        }
        guard device.id != identity else { return }
        device.discoveryIDs = device.discoveryAliases.filter { Self.isStableIdentity($0) }
        device.discoveryID = nil
        device.id = identity
        // Pairing markers are not moved between identities. The persistent
        // client certificate plus a successful connection creates a new marker.
    }

    nonisolated private static func isStableIdentity(
        _ id: String
    ) -> Bool {
        let lowered = id.lowercased()

        guard lowered.hasPrefix("androidtv-") else {
            return false
        }

        let suffix = lowered.dropFirst(
            "androidtv-".count
        )

        return suffix.count == 32 &&
            suffix.allSatisfy {
                $0.isNumber ||
                ("a"..."f").contains(
                    String($0)
                )
            }
    }

    static func key(
        for command: RemoteCommand
    ) throws -> Key {
        switch command {
        case .power:
            return .KEYCODE_POWER
        case .up:
            return .KEYCODE_DPAD_UP
        case .down:
            return .KEYCODE_DPAD_DOWN
        case .left:
            return .KEYCODE_DPAD_LEFT
        case .right:
            return .KEYCODE_DPAD_RIGHT
        case .select:
            return .KEYCODE_DPAD_CENTER
        case .back:
            return .KEYCODE_BACK
        case .home:
            return .KEYCODE_HOME
        case .volumeUp:
            return .KEYCODE_VOLUME_UP
        case .volumeDown:
            return .KEYCODE_VOLUME_DOWN
        case .mute:
            return .KEYCODE_VOLUME_MUTE
        case .rewind:
            return .KEYCODE_MEDIA_REWIND
        case .play:
            return .KEYCODE_MEDIA_PLAY
        case .pause:
            return .KEYCODE_MEDIA_PAUSE
        case .fastForward:
            return .KEYCODE_MEDIA_FAST_FORWARD
        case .channelUp:
            return .KEYCODE_CHANNEL_UP
        case .channelDown:
            return .KEYCODE_CHANNEL_DOWN
        case .menu:
            return .KEYCODE_MENU
        case .guide:
            return .KEYCODE_GUIDE
        case .info:
            return .KEYCODE_INFO
        case .digit0: return .KEYCODE_0
        case .digit1: return .KEYCODE_1
        case .digit2: return .KEYCODE_2
        case .digit3: return .KEYCODE_3
        case .digit4: return .KEYCODE_4
        case .digit5: return .KEYCODE_5
        case .digit6: return .KEYCODE_6
        case .digit7: return .KEYCODE_7
        case .digit8: return .KEYCODE_8
        case .digit9: return .KEYCODE_9
        }
    }

    private func schedulePairingExpiry() {
        pairingExpiryTask?.cancel()

        pairingExpiryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(
                nanoseconds: 120_000_000_000
            )

            guard !Task.isCancelled,
                  let self else {
                return
            }

            self.pairing?.close()
            self.pairing = nil
            self.pairingExpiryTask = nil
        }
    }

    private static func controlError(for error: AndroidTVLinkError) -> TVControlError {
        switch error {
        case .notPaired:
            return .permissionDenied("Android TV no longer recognizes Orbit. Pair it again.")
        case .noAnswer:
            return .transport("Android TV did not respond in time.")
        case .serviceNotRunning:
            // The first sentence is the title on the remote's status bar.
            return .transport("No remote service. The device at this address is on, but isn’t accepting remotes. Restart your TV or box. If that doesn’t help, check in its app settings that Android TV Remote Service is enabled.")
        default:
            return .transport("Orbit can’t reach Android TV. Make sure it is awake and on the same Wi-Fi network, then try again.")
        }
    }

    private static func userMessage(for error: AndroidTVLinkError) -> String {
        switch error {
        case .wrongCode:
            return "That code does not match the one on your TV. Try again."
        case .unsupportedKey:
            return "Orbit can’t pair with this device yet, because it uses a security key Orbit doesn’t support."
        default:
            return "Orbit could not complete Android TV pairing. Make sure the TV is on the same Wi-Fi network and try again."
        }
    }
}

/// Where the two Android TV services listen. Tests use their own.
struct AndroidTVPorts: Sendable {
    /// Where the TV really is, when a test only pretends its address.
    var host: String?
    var remote: UInt16 = 6466
    var pairing: UInt16 = 6467
    var writeLimit = AndroidTVLink.longestWrite
    /// Tests stand in for the phone's network.
    var write: AndroidTVLink.Writer?
}

private struct AndroidTVPairingMarker: Codable {
    var pairedAt: Date = Date()
}

final class AndroidTVServerKeyBox: @unchecked Sendable {
    private let lock = NSLock()
    private var key: SecKey?

    func set(_ key: SecKey) {
        lock.lock()
        self.key = key
        lock.unlock()
    }

    func get() -> SecKey? {
        lock.lock()
        defer { lock.unlock() }
        return key
    }
}

final class AdapterCallbackGate<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Error>?
    private var timeoutTask: Task<Void, Never>?
    private var result: Swift.Result<Value, Error>?

    // The completion may race cancellation, timeout, or even installation.
    // Keep the winning result until the sole waiter can consume it.
    @MainActor
    func wait(start: @MainActor () -> Void) async throws -> Value {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                if let result {
                    lock.unlock()
                    continuation.resume(with: result)
                    return
                }
                self.continuation = continuation
                lock.unlock()
                if Task.isCancelled {
                    fail(CancellationError())
                } else {
                    start()
                }
            }
        } onCancel: {
            self.fail(CancellationError())
        }
    }

    func succeed(_ value: Value) {
        finish(.success(value))
    }

    func fail(_ error: Error) {
        finish(.failure(error))
    }

    func fail(
        after timeout: TimeInterval,
        with error: Error
    ) {
        let task = Task { [weak self] in
            try? await Task.sleep(
                nanoseconds: UInt64(
                    max(0, timeout) * 1_000_000_000
                )
            )

            guard !Task.isCancelled else {
                return
            }

            self?.fail(error)
        }

        lock.lock()

        if result != nil {
            lock.unlock()
            task.cancel()
            return
        }

        timeoutTask?.cancel()
        timeoutTask = task
        lock.unlock()
    }

    private func finish(
        _ result: Swift.Result<Value, Error>
    ) {
        lock.lock()

        guard self.result == nil else {
            lock.unlock()
            return
        }

        self.result = result
        let continuation = self.continuation
        self.continuation = nil
        let timeoutTask = self.timeoutTask
        self.timeoutTask = nil
        lock.unlock()

        timeoutTask?.cancel()

        switch result {
        case .success(let value):
            continuation?.resume(returning: value)
        case .failure(let error):
            continuation?.resume(throwing: error)
        }
    }
}



// This is a shortcut catalog, not an inventory of installed TV apps.
enum AndroidTVAppShortcuts {
    private static let links: [(id: String, name: String, link: String)] = [
        ("youtube", "YouTube", "https://www.youtube.com"),
        ("netflix", "Netflix", "https://www.netflix.com"),
        ("disneyplus", "Disney+", "https://www.disneyplus.com"),
        ("primevideo", "Prime Video", "https://www.primevideo.com")
    ]
    static var available: [TVApp] { links.map { TVApp(id: $0.id, name: $0.name) } }
    static func link(for id: String) -> String? { links.first { $0.id == id }?.link }
}

// Observe only a field-3 RemoteError echoing a field-90 app-link request.
// A generic error or unrelated key error does not imply a missing app.
enum AndroidTVAppLinkCodec {
    static func encodeVarint(_ value: UInt) -> [UInt8] {
        var value = value
        var bytes: [UInt8] = []
        repeat {
            var byte = UInt8(value & 0x7f)
            value >>= 7
            if value != 0 { byte |= 0x80 }
            bytes.append(byte)
        } while value != 0
        return bytes
    }

    static func frame(_ payload: Data) -> Data {
        Data(encodeVarint(UInt(payload.count))) + payload
    }

    enum Varint {
        case value(Int, Int)
        case incomplete
        case invalid
    }

    /// Lengths and tags fit in five bytes. Values may use ten, which is how
    /// a negative number is sent.
    static func varint(_ bytes: [UInt8], at offset: Int, limit: Int = 5) -> Varint {
        var value = 0
        for index in 0..<limit {
            guard offset + index < bytes.count else { return .incomplete }
            let byte = bytes[offset + index]
            value |= Int(byte & 0x7f) << (7 * index)
            if byte & 0x80 == 0 { return .value(value, offset + index + 1) }
        }
        return .invalid
    }

    struct Field {
        let number: Int
        let bytes: [UInt8]
        let scalar: Int?
    }

    static func fields(_ bytes: [UInt8]) -> [Field]? {
        var index = 0
        var result: [Field] = []
        while index < bytes.count {
            guard case .value(let key, let next) = varint(bytes, at: index), key >> 3 > 0 else { return nil }
            index = next
            let number = key >> 3
            switch key & 7 {
            case 0:
                guard case .value(let value, let end) = varint(bytes, at: index, limit: 10) else { return nil }
                result.append(Field(number: number, bytes: [], scalar: value))
                index = end
            case 2:
                guard case .value(let count, let start) = varint(bytes, at: index),
                      count <= bytes.count - start else { return nil }
                result.append(Field(number: number, bytes: Array(bytes[start..<start + count]), scalar: nil))
                index = start + count
            case 1, 5:
                let count = key & 7 == 1 ? 8 : 4
                guard count <= bytes.count - index else { return nil }
                index += count
            default: return nil
            }
        }
        return result
    }

    static func rejectedLink(_ message: [UInt8]) -> String? {
        guard let error = fields(message)?.first(where: { $0.number == 3 && $0.scalar == nil }),
              let errorFields = fields(error.bytes),
              errorFields.first(where: { $0.number == 1 })?.scalar == 1,
              let original = errorFields.first(where: { $0.number == 2 && $0.scalar == nil }),
              let appLink = fields(original.bytes)?.first(where: { $0.number == 90 && $0.scalar == nil }),
              let link = fields(appLink.bytes)?.first(where: { $0.number == 1 && $0.scalar == nil }) else { return nil }
        return String(bytes: link.bytes, encoding: .utf8)
    }
}

final class AndroidTVAppLinkObserver: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer: [UInt8] = []
    private var disabled = false
    private var disconnectedFlag = false
    private var pending: (token: UUID, link: String, rejected: Bool)?

    var disconnected: Bool {
        lock.lock(); defer { lock.unlock() }
        return disconnectedFlag
    }

    func markDisconnected() {
        lock.lock(); defer { lock.unlock() }
        disconnectedFlag = true
    }

    func begin(link: String) -> UUID {
        lock.lock(); defer { lock.unlock() }
        let token = UUID()
        pending = (token, link, false)
        return token
    }

    func finish(token: UUID) {
        lock.lock(); defer { lock.unlock() }
        if pending?.token == token { pending = nil }
    }

    func rejected(token: UUID) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return pending?.token == token && pending?.rejected == true
    }

    func receive(_ data: Data) {
        lock.lock(); defer { lock.unlock() }
        guard !disabled else { return }
        guard data.count <= 65_536 - buffer.count else {
            buffer.removeAll(); disabled = true; return
        }
        buffer.append(contentsOf: data)
        while !buffer.isEmpty {
            switch AndroidTVAppLinkCodec.varint(buffer, at: 0) {
            case .incomplete: return
            case .invalid:
                buffer.removeAll(); disabled = true; return
            case .value(let count, let start):
                guard count <= 65_536 - start else { buffer.removeAll(); disabled = true; return }
                guard count <= buffer.count - start else { return }
                let end = start + count
                if let link = AndroidTVAppLinkCodec.rejectedLink(Array(buffer[start..<end])),
                   var request = pending, request.link == link {
                    request.rejected = true
                    pending = request
                }
                buffer.removeFirst(end)
            }
        }
    }
}

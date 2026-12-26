import Foundation
import Security
import CryptoKit
@preconcurrency import Network
@preconcurrency import AndroidTVRemoteControl

@MainActor
final class AndroidTVAdapter: TVControlling {
    private(set) var device: TVDevice
    private let expectedIdentity: String?

    private var serverKeyBox = AndroidTVServerKeyBox()
    private let eventEmitter = TVAdapterEventEmitter()

    var events: AsyncStream<TVAdapterEvent> {
        eventEmitter.stream
    }

    private var tlsManager: TLSManager?
    private var cryptoManager: CryptoManager?
    private var pairingManager: PairingManager?
    private var remoteManager: RemoteManager?
    private var pairingExpiryTask: Task<Void, Never>?
    private var remoteGeneration = 0
    private var pressed = NativePressLedger()
    private var appLinkObserver: AndroidTVAppLinkObserver?
    private var lifecycleGeneration = 0
    private var cancelPairingWait: (() -> Void)?
    private var cancelRemoteWait: (() -> Void)?

    init(device: TVDevice, expectedIdentity: String? = nil) {
        self.device = device
        self.expectedIdentity = expectedIdentity
    }

    func identifyForSelection() async throws -> TVDevice {
        try prepareProtocolManagersIfNeeded()
        defer {
            remoteGeneration += 1
            remoteManager?.stateChanged = nil
            remoteManager?.receiveData = nil
            remoteManager?.disconnect()
            remoteManager = nil
            appLinkObserver = nil
        }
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
        try prepareProtocolManagersIfNeeded()

        if hasPairingMarker {
            do {
                try await connectRemote()
                return connectedInfo()
            } catch let error as TVControlError {
                guard case .permissionDenied = error else {
                    throw error
                }

                let pairingServiceReachable =
                    await LocalTCPProbe.isReachable(
                        host: device.host,
                        port: 6467,
                        timeout: 1.0
                    )

                guard lifecycleGeneration == generation else { throw CancellationError() }
                try Task.checkCancellation()
                guard pairingServiceReachable else {
                    throw TVControlError.transport(
                        "Android TV rejected the saved pairing identity, but its pairing service is not reachable yet. Make sure the TV is awake and try again."
                    )
                }

                PairingCredentialStore.remove(
                    platform: .androidTV,
                    deviceID: device.id
                )
                if expectedIdentity != nil {
                    throw TVControlError.permissionDenied("Android TV no longer recognizes Orbit. Tap Reconnect to pair it again.")
                }

                remoteGeneration += 1
                remoteManager?.stateChanged = nil
                remoteManager?.disconnect()
                remoteManager = nil
            }
        } else {
            // The pairing marker is only Orbit's local hint. The TV
            // actually trusts the persistent client certificate. Try the
            // remote service once before showing a new pairing code so a
            // previously paired TV discovered under a new IP/name can be
            // recognized by its server-key fingerprint without prompting.
            do {
                try await connectRemote()

                try? PairingCredentialStore.save(
                    AndroidTVPairingMarker(),
                    platform: .androidTV,
                    deviceID: device.id
                )

                return connectedInfo()
            } catch let error as TVControlError {
                guard case .permissionDenied = error else {
                    throw error
                }

                remoteGeneration += 1
                remoteManager?.stateChanged = nil
                remoteManager?.disconnect()
                remoteManager = nil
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
        cancelPairingWait?()
        cancelPairingWait = nil
        cancelRemoteWait?()
        cancelRemoteWait = nil
        pairingExpiryTask?.cancel()
        pairingExpiryTask = nil

        pairingManager?.stateChanged = nil
        pairingManager?.disconnect()
        pairingManager = nil

        remoteGeneration += 1
        let oldManager = remoteManager
        remoteManager = nil
        appLinkObserver = nil
        oldManager?.receiveData = nil
        oldManager?.stateChanged = nil
        let held = pressed.drain()
        if let oldManager {
            for command in held {
                if let key = try? key(for: command) {
                    try? sendKeyFrame(KeyPress(key, .END_LONG), using: oldManager)
                }
            }
            // The pinned package sends asynchronously without an ACK.
            // Give queued releases a short opportunity to flush.
            if !held.isEmpty {
                try? await Task.sleep(nanoseconds: 80_000_000)
            }
            oldManager.disconnect()
        }
    }

    func pairingRequirement() async throws -> TVPairingRequirement {
        try Task.checkCancellation()
        try prepareProtocolManagersIfNeeded()

        if pairingManager != nil {
            return .pin(
                length: 6,
                message: "Enter the 6-character code shown on your TV."
            )
        }

        resetProtocolManagers()
        try prepareProtocolManagersIfNeeded()
        guard let tlsManager,
              let cryptoManager else {
            throw TVControlError.invalidResponse
        }

        let manager = PairingManager(
            tlsManager,
            cryptoManager
        )
        pairingManager = manager

        let gate = AdapterCallbackGate<TVPairingRequirement>()
        cancelPairingWait = { gate.fail(CancellationError()) }

        do {
            let requirement = try await gate.wait {
                gate.fail(
                    after: 12,
                    with: TVControlError.transport(
                        "Android TV did not start pairing in time. Make sure it is awake and on the same Wi-Fi network."
                    )
                )

                manager.stateChanged = { state in
                    switch state {
                    case .waitingCode:
                        gate.succeed(
                            .pin(
                                length: 6,
                                message: "Enter the 6-character code shown on your TV."
                            )
                        )

                    case .error(let error):
                        gate.fail(
                            TVControlError.permissionDenied(
                                AndroidTVAdapter.userMessage(
                                    for: error
                                )
                            )
                        )

                    default:
                        break
                    }
                }

                manager.connect(
                    device.host,
                    "Orbit",
                    "atvremote",
                    timeout: 10
                )
            }

            try Task.checkCancellation()
            guard pairingManager === manager else { throw CancellationError() }
            if let expectedIdentity, observedServerIdentity() != expectedIdentity {
                throw TVControlError.transport("The saved Android TV could not be verified during pairing.")
            }
            cancelPairingWait = nil
            schedulePairingExpiry()
            return requirement
        } catch {
            manager.stateChanged = nil
            manager.disconnect()

            if pairingManager === manager {
                pairingManager = nil
                cancelPairingWait = nil
            }

            throw error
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

        guard let manager = pairingManager else {
            throw TVControlError.permissionDenied(
                "Pairing expired. Start connecting to the TV again."
            )
        }

        pairingExpiryTask?.cancel()
        pairingExpiryTask = nil

        let gate = AdapterCallbackGate<Void>()
        cancelPairingWait = { gate.fail(CancellationError()) }

        do {
            try await gate.wait {
                gate.fail(
                    after: 12,
                    with: TVControlError.permissionDenied(
                        "Android TV did not confirm the pairing code in time. Start pairing again."
                    )
                )

                manager.stateChanged = { state in
                    switch state {
                    case .successPaired:
                        gate.succeed(())

                    case .error(let error):
                        gate.fail(
                            TVControlError.permissionDenied(
                                AndroidTVAdapter.userMessage(
                                    for: error
                                )
                            )
                        )

                    default:
                        break
                    }
                }

                manager.sendSecret(code)
            }
            try Task.checkCancellation()
            guard pairingManager === manager else { throw CancellationError() }
        } catch {
            let wasCurrent = pairingManager === manager
            manager.stateChanged = nil
            manager.disconnect()

            if wasCurrent {
                pairingManager = nil
                cancelPairingWait = nil
            }

            guard wasCurrent, !Task.isCancelled else { throw CancellationError() }
            if let controlError =
                    error as? TVControlError,
               case .permissionDenied = controlError,
               (try? await pairingRequirement()) != nil {
                throw TVControlError.permissionDenied(
                    "That code was not accepted. A new code is shown on your TV — enter the new code to try again."
                )
            }

            throw error
        }

        cancelPairingWait = nil
        manager.stateChanged = nil
        manager.disconnect()
        pairingManager = nil

        try await connectRemote()
        try PairingCredentialStore.save(
            AndroidTVPairingMarker(),
            platform: .androidTV,
            deviceID: device.id
        )
    }

    func send(_ command: RemoteCommand) async throws {
        guard let manager = remoteManager else { throw TVControlError.unreachable }
        try sendKeyFrame(KeyPress(try key(for: command), .SHORT), using: manager)
    }

    func beginPress(_ command: RemoteCommand) async throws {
        guard let manager = remoteManager else { throw TVControlError.unreachable }
        let key = try key(for: command)
        guard pressed.begin(command) else { return }
        try sendKeyFrame(KeyPress(key, .START_LONG), using: manager)
    }

    func endPress(_ command: RemoteCommand) async throws {
        guard pressed.contains(command) else { return }
        guard let manager = remoteManager else { throw TVControlError.unreachable }
        try sendKeyFrame(KeyPress(try key(for: command), .END_LONG), using: manager)
        pressed.released(command)
    }

    private func sendKeyFrame(_ press: KeyPress, using manager: RemoteManager) throws {
        let payload = press.data
        manager.send(AndroidTVAppLinkCodec.frame(payload))
    }

    func send(text: String) async throws {
        throw TVControlError.unsupported
    }

    func apps() async throws -> [TVApp] {
        guard remoteManager != nil else { throw TVControlError.unreachable }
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
        guard let manager = remoteManager, let observer = appLinkObserver else {
            throw TVControlError.unreachable
        }
        guard let link = AndroidTVAppShortcuts.link(for: app.id) else {
            throw TVControlError.unsupported
        }
        let generation = remoteGeneration
        let token = observer.begin(link: link)
        defer { observer.finish(token: token) }
        // DeepLink is already provided by the pinned MIT package. Only
        // allowlisted ASCII HTTPS URLs are used, not arbitrary intents.
        let payload = DeepLink(link).data
        manager.send(AndroidTVAppLinkCodec.frame(payload))
        // The protocol does not affirm that an app opened. Observe explicit
        // correlated rejections briefly, but never claim an install check.
        try await Task.sleep(nanoseconds: 900_000_000)
        guard remoteGeneration == generation, remoteManager === manager else { throw CancellationError() }
        if observer.disconnected { throw TVControlError.unreachable }
        if observer.rejected(token: token) {
            throw TVControlError.rejected(status: nil,
                message: "The TV rejected this app shortcut. Make sure the app is installed and supports opening links.")
        }
    }

    func select(input: TVInput) async throws {
        guard let manager = remoteManager else {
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

        try sendKeyFrame(KeyPress(key), using: manager)
    }

    private var capabilities: Set<TVCapability> {
        [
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
        ]
    }

    private var hasPairingMarker: Bool {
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

    private func prepareProtocolManagersIfNeeded() throws {
        if tlsManager != nil,
           cryptoManager != nil {
            return
        }

        let identity = try AndroidTVIdentityProvider.loadOrCreateIdentity()
        let publicKey = try AndroidTVIdentityProvider.publicKey(
            from: identity
        )

        let tls = TLSManager { [identity] in
            .Result(
                AndroidTVIdentityProvider.importedIdentityItems(
                    identity: identity
                )
            )
        }

        tls.secTrustClosure = { [serverKeyBox] trust in
            if let key = SecTrustCopyKey(trust) {
                serverKeyBox.set(key)
            }
        }

        let crypto = CryptoManager()
        crypto.clientPublicCertificate = { [publicKey] in
            .Result(publicKey)
        }
        crypto.serverPublicCertificate = { [serverKeyBox] in
            guard let key = serverKeyBox.get() else {
                return .Error(.noServerPublicCertificate)
            }
            return .Result(key)
        }

        tlsManager = tls
        cryptoManager = crypto
    }

    private func resetProtocolManagers() {
        serverKeyBox = AndroidTVServerKeyBox()
        tlsManager = nil
        cryptoManager = nil
    }

    private func connectRemote() async throws {
        resetProtocolManagers()
        try prepareProtocolManagersIfNeeded()

        guard let tlsManager else {
            throw TVControlError.invalidResponse
        }

        let info = CommandNetwork.DeviceInfo(
            "iPhone",
            "Orbit",
            "1.0",
            Bundle.main.bundleIdentifier ?? "Orbit",
            Bundle.main.object(
                forInfoDictionaryKey: "CFBundleVersion"
            ) as? String ?? "1"
        )

        try Task.checkCancellation()
        remoteGeneration += 1
        let generation = remoteGeneration
        cancelRemoteWait?()
        cancelRemoteWait = nil

        if let previousManager = remoteManager {
            previousManager.stateChanged = nil
            previousManager.disconnect()
            remoteManager = nil
        }

        let manager = RemoteManager(
            tlsManager,
            info
        )
        remoteManager = manager
        let observer = AndroidTVAppLinkObserver()
        appLinkObserver = observer
        manager.receiveData = { data, error in
            if error != nil { observer.markDisconnected(); return }
            if let data { observer.receive(data) }
        }

        let gate = AdapterCallbackGate<Void>()
        cancelRemoteWait = { gate.fail(CancellationError()) }

        do {
            try await gate.wait {
                gate.fail(
                    after: 8,
                    with: TVControlError.transport(
                        "Android TV did not respond in time."
                    )
                )

                manager.stateChanged = { state in
                    switch state {
                    case .paired:
                        gate.succeed(())

                    case .error(let error):
                        if AndroidTVAdapter.requiresRepair(
                            for: error
                        ) {
                            gate.fail(
                                TVControlError.permissionDenied(
                                    "Android TV no longer recognizes Orbit. Pair it again."
                                )
                            )
                        } else {
                            gate.fail(
                                TVControlError.transport(
                                    AndroidTVAdapter.userMessage(
                                        for: error
                                    )
                                )
                            )
                        }

                    default:
                        break
                    }
                }

                manager.connect(
                    device.host,
                    timeout: 6
                )
            }
            try Task.checkCancellation()
            guard remoteGeneration == generation, remoteManager === manager else { throw CancellationError() }
        } catch {
            manager.stateChanged = nil
            manager.disconnect()

            manager.receiveData = nil
            if remoteManager === manager {
                remoteManager = nil
                appLinkObserver = nil
                cancelRemoteWait = nil
            }

            try Task.checkCancellation()
            if let expectedIdentity {
                guard observedServerIdentity() == expectedIdentity else {
                    throw TVControlError.transport("The saved Android TV could not be verified at this address.")
                }
            }
            throw error
        }

        cancelRemoteWait = nil
        guard let identity = observedServerIdentity() else {
            manager.stateChanged = nil
            manager.disconnect()
            remoteManager = nil
            throw TVControlError.invalidResponse
        }
        do {
            try acceptObservedIdentity(identity)
        } catch {
            manager.stateChanged = nil
            manager.disconnect()
            remoteManager = nil
            throw error
        }

        device.capabilities = capabilities
        manager.stateChanged = { [weak self, weak manager] state in
            switch state {
            case .error(let error):
                observer.markDisconnected()
                let message = AndroidTVAdapter.userMessage(
                    for: error
                )

                Task { @MainActor [weak self, weak manager] in
                    guard let self,
                          let manager,
                          self.remoteGeneration == generation,
                          self.remoteManager === manager else {
                        return
                    }

                    self.eventEmitter.yield(
                        .disconnected(
                            message: message
                        )
                    )
                }

            default:
                break
            }
        }
    }

    #if DEBUG
    /// Explicit research hook only; never used during discovery, pairing,
    /// or automatic reconnect. No credential or device-store changes.
    func makeSonySupplement() -> SonyBraviaSupplement? {
        guard remoteManager != nil, let observer = appLinkObserver,
              !observer.disconnected, observedServerIdentity() == device.id else { return nil }
        let generation = remoteGeneration
        let identity = device.id
        return SonyBraviaSupplement(device: device) { [weak self, weak observer] in
            guard let self, let observer, !observer.disconnected else { return false }
            return self.remoteGeneration == generation && self.remoteManager != nil &&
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
            throw TVControlError.transport("The saved Android TV could not be verified at this address.")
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

    private func key(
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

            self.pairingManager?.stateChanged = nil
            self.pairingManager?.disconnect()
            self.pairingManager = nil
            self.pairingExpiryTask = nil
        }
    }

    nonisolated private static func requiresRepair(
        for error: AndroidTVRemoteControlError
    ) -> Bool {
        let underlying: Error

        switch error {
        case .connectionFailed(let error),
             .connectionWaitingError(let error):
            underlying = error
        default:
            return false
        }

        guard let networkError =
                underlying as? NWError else {
            return false
        }

        if case .tls = networkError {
            return true
        }

        return false
    }

    nonisolated private static func userMessage(
        for error: AndroidTVRemoteControlError
    ) -> String {
        switch error {
        case .wrongCode:
            return "That code does not match the one on your TV. Try again."
        case .invalidCode:
            return "Enter the 6-character hexadecimal code shown on your TV."
        default:
            return "Orbit could not complete Android TV pairing. Make sure the TV is on the same Wi-Fi network and try again."
        }
    }
}

private struct AndroidTVPairingMarker: Codable {
    var pairedAt: Date = Date()
}

private final class AndroidTVServerKeyBox: @unchecked Sendable {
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
    static func frame(_ payload: Data) -> Data {
        var length = UInt(payload.count)
        var bytes: [UInt8] = []
        repeat {
            var byte = UInt8(length & 0x7f)
            length >>= 7
            if length != 0 { byte |= 0x80 }
            bytes.append(byte)
        } while length != 0
        var result = Data(bytes)
        result.append(payload)
        return result
    }

    enum Varint {
        case value(Int, Int)
        case incomplete
        case invalid
    }

    static func varint(_ bytes: [UInt8], at offset: Int) -> Varint {
        var value = 0
        for index in 0..<5 {
            guard offset + index < bytes.count else { return .incomplete }
            let byte = bytes[offset + index]
            value |= Int(byte & 0x7f) << (7 * index)
            if byte & 0x80 == 0 { return .value(value, offset + index + 1) }
        }
        return .invalid
    }

    private struct Field {
        let number: Int
        let bytes: [UInt8]
        let scalar: Int?
    }

    private static func fields(_ bytes: [UInt8]) -> [Field]? {
        var index = 0
        var result: [Field] = []
        while index < bytes.count {
            guard case .value(let key, let next) = varint(bytes, at: index), key >> 3 > 0 else { return nil }
            index = next
            let number = key >> 3
            switch key & 7 {
            case 0:
                guard case .value(let value, let end) = varint(bytes, at: index) else { return nil }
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

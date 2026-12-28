import Foundation
import Security

@MainActor
final class SamsungTizenAdapter: NSObject, TVControlling {
    private(set) var device: TVDevice
    var onStage: ((TVConnectionStage) -> Void)?
    private let expectedIdentity: String?

    private static let appName = "Orbit"
    private static let restPort = 8001
    private static let securePort = 8002

    let restSession: URLSession
    private let ownsRestSession: Bool
    private let trustDelegate: LocalTVTrust
    private let eventEmitter = TVAdapterEventEmitter()
    /// Lets tests stand in for the TV without a network.
    var makeTransport: ((URL) -> JSONWebSocketTransport)?
    var soundReader = TVSoundReader.samsung
    private var openedApp: String?

    private var transport: JSONWebSocketTransport?
    private var connectionGeneration = 0
    private var pressed = NativePressLedger()
    private var metadata: SamsungTVMetadata?
    /// Kept until this connection ends.
    private var knownApps: [TVApp]?

    var events: AsyncStream<TVAdapterEvent> {
        eventEmitter.stream
    }

    var isOpen: Bool { transport?.isOpen == true }

    static func hasStoredCredential(
        for device: TVDevice
    ) -> Bool {
        let candidateIDs =
            [device.id] +
            Array(device.discoveryAliases)

        return candidateIDs.contains { deviceID in
            (try? PairingCredentialStore.load(
                SamsungCredential.self,
                platform: .samsung,
                deviceID: deviceID
            )) != nil
        }
    }

    init(device: TVDevice, expectedIdentity: String? = nil, restSession: URLSession? = nil) {
        self.device = device
        self.expectedIdentity = expectedIdentity

        ownsRestSession = restSession == nil
        self.restSession = restSession ?? URLSession(
            configuration: Self.restConfiguration(),
            delegate: SamsungMetadataRedirectDelegate(),
            delegateQueue: nil
        )
        self.trustDelegate = LocalTVTrust(
            host: device.host
        )
    }

    static func restConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 2.5
        configuration.timeoutIntervalForResource = 4.0
        configuration.waitsForConnectivity = false
        return configuration
    }

    // iOS keeps a session, and everything it holds, until it is told that the
    // session is over. Each search and each new connection makes one.
    deinit {
        if ownsRestSession { restSession.finishTasksAndInvalidate() }
    }

    func identify() async throws -> TVDevice {
        let metadata = try await fetchMetadata()
        guard metadata.stableID?.isEmpty == false else { throw TVControlError.invalidResponse }
        let identified = resolvedDevice(from: metadata)
        guard TVReconnectIdentity.expectedID(for: identified) != nil,
              expectedIdentity == nil || identified.id == expectedIdentity else { throw TVControlError.invalidResponse }
        return identified
    }

    func connect() async throws -> TVConnectionInfo {
        do {
            let info = try await openConnection()
            trustDelegate.remember(.samsung, deviceID: device.id)
            return info
        } catch {
            throw trustDelegate.refusal(.samsung, deviceID: device.id) ?? error
        }
    }

    private func openConnection() async throws -> TVConnectionInfo {
        await disconnect()
        try Task.checkCancellation()
        let generation = connectionGeneration

        let metadata = try await fetchMetadata()
        try Task.checkCancellation()
        guard connectionGeneration == generation else { throw CancellationError() }
        self.metadata = metadata
        onStage?(.network)

        let identified = resolvedDevice(from: metadata)
        guard metadata.stableID?.isEmpty == false,
              TVReconnectIdentity.expectedID(for: identified) != nil else {
            throw TVControlError.transport("Samsung TV did not return a stable device identity.")
        }
        if let expectedIdentity {
            guard let stableID = metadata.stableID, !stableID.isEmpty,
                  identified.id == expectedIdentity else {
                throw TVControlError.otherDevice
            }
        }
        device = identified
        onStage?(.identity)

        let storedCredential = try? PairingCredentialStore.load(
            SamsungCredential.self,
            platform: .samsung,
            deviceID: device.id
        )
        trustDelegate.expect(.samsung, deviceID: device.id, hasPairing: storedCredential != nil)

        let url = try remoteURL(
            token: storedCredential?.token
        )

        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 86_400
        configuration.waitsForConnectivity = false

        let transport = makeTransport?(url) ?? JSONWebSocketTransport(
            url: url,
            configuration: configuration,
            delegate: trustDelegate
        )
        self.transport = transport
        var connected = false
        defer {
            if !connected {
                transport.disconnect()
                if self.transport === transport { self.transport = nil }
            }
        }

        transport.onUnexpectedClose = { [weak self, weak transport] error in
            guard let self, let transport, self.transport === transport else { return }
            self.eventEmitter.yield(.disconnected(message: error?.localizedDescription))
        }

        transport.start()

        let envelope = try await handshake(
            on: transport, generation: generation, hasPairing: storedCredential != nil
        )

        if let token = envelope.token,
           !token.isEmpty {
            try? PairingCredentialStore.save(
                SamsungCredential(token: token),
                platform: .samsung,
                deviceID: device.id
            )
        }

        let connectedDeviceID = device.id
        transport.onEvent = { [weak self, weak transport] data in
            // A late message from an old connection must not remove the
            // pairing of the one in use.
            guard let self, let transport, self.transport === transport,
                  Self.eventName(data) == "ms.channel.unauthorized" else { return }
            PairingCredentialStore.remove(platform: .samsung, deviceID: connectedDeviceID)
            self.eventEmitter.yield(.pairingRevoked(
                message: "Your Samsung TV removed Orbit. Tap Reconnect, then choose Allow on the TV."
            ))
        }

        connected = true
        return TVConnectionInfo(
            state: metadata.isPoweredOff ? .off : .connected,
            capabilities: device.capabilities,
            pairingRequirement: .none
        )
    }

    /// TVs may send other messages before their answer. Those say nothing
    /// about permission, so only a clear yes, no or timeout ends the wait.
    private func handshake(
        on transport: JSONWebSocketTransport, generation: Int, hasPairing: Bool
    ) async throws -> SamsungWebSocketEnvelope {
        let deadline = ProcessInfo.processInfo.systemUptime + (hasPairing ? 8 : 60)
        while true {
            let data: Data
            do {
                data = try await transport.nextEvent(
                    timeout: max(0.01, deadline - ProcessInfo.processInfo.systemUptime)
                )
            } catch {
                // The TV is still there, so nobody answered its question.
                // Asking again by itself would only show it once more.
                guard !hasPairing, !Task.isCancelled, !(error is CancellationError), transport.isOpen else { throw error }
                throw Self.notAllowed
            }
            try Task.checkCancellation()
            guard connectionGeneration == generation, self.transport === transport else {
                throw CancellationError()
            }
            onStage?(.negotiation)
            switch Self.eventName(data) {
            case "ms.channel.connect":
                return try parseEnvelope(data)
            case "ms.channel.unauthorized":
                if hasPairing, expectedIdentity == device.id {
                    PairingCredentialStore.remove(platform: .samsung, deviceID: device.id)
                }
                throw TVControlError.permissionDenied(
                    "Orbit was blocked on your Samsung TV. On the TV, open Settings → General (or General & Privacy) → External Device Manager → Device Connection Manager → Device List, remove Orbit, then tap Reconnect and choose Allow."
                )
            case "ms.channel.timeOut":
                throw Self.notAllowed
            default:
                guard ProcessInfo.processInfo.systemUptime < deadline else {
                    throw hasPairing ? TVControlError.unreachable : Self.notAllowed
                }
            }
        }
    }

    private static let notAllowed = TVControlError.permissionDenied(
        "Check your Samsung TV and allow Orbit to connect."
    )

    static func eventName(_ data: Data) -> String? {
        (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["event"] as? String
    }

    func disconnect() async {
        connectionGeneration += 1
        knownApps = nil
        openedApp = nil
        let oldTransport = transport
        transport = nil
        let held = pressed.drain()
        if let oldTransport {
            oldTransport.onEvent = nil
            oldTransport.onUnexpectedClose = nil
            // Detach first, then best-effort release on that exact socket.
            // A dead socket cannot deliver Release; never replay it to a new TV.
            for command in held {
                guard let key = try? Self.key(for: command) else { continue }
                try? await oldTransport.sendJSONObject(keyMessage(key, command: "Release"), timeout: 0.25)
            }
            oldTransport.disconnect()
        }
    }

    func send(_ command: RemoteCommand) async throws {
        try await sendKey(
            try Self.key(for: command),
            command: "Click"
        )
    }

    func beginPress(_ command: RemoteCommand) async throws {
        guard let transport else { throw TVControlError.unreachable }
        let key = try Self.key(for: command)
        guard pressed.begin(command) else { return }
        try await transport.sendJSONObject(keyMessage(key, command: "Press"), timeout: 2)
    }

    func endPress(_ command: RemoteCommand) async throws {
        guard pressed.contains(command) else { return }
        guard let transport else { throw TVControlError.unreachable }
        let key = try Self.key(for: command)
        try await transport.sendJSONObject(keyMessage(key, command: "Release"), timeout: 1)
        if self.transport === transport { pressed.released(command) }
    }

    func send(text: String) async throws {
        guard !text.isEmpty else { return }

        let encoded = Data(
            text.utf8
        ).base64EncodedString()

        // Both halves go to the same connection, never the second half to a
        // new one.
        guard let transport else { throw TVControlError.unreachable }
        try await transport.sendJSONObject([
            "method": "ms.remote.control",
            "params": [
                "Cmd": encoded,
                "DataOfCmd": "base64",
                "TypeOfRemote": "SendInputString"
            ]
        ])
        try await transport.sendJSONObject([
            "method": "ms.remote.control",
            "params": ["TypeOfRemote": "SendInputEnd"]
        ])
    }

    func apps() async throws -> [TVApp] {
        guard transport != nil else { throw TVControlError.unreachable }
        if let knownApps { return knownApps }
        let generation = connectionGeneration
        let found = try await appClient.installed()
        guard connectionGeneration == generation else { throw CancellationError() }
        // An empty answer isn't kept, so Try Again really asks again.
        if !found.isEmpty { knownApps = found }
        return found
    }

    func inputs() async throws -> [TVInput] {
        [
            TVInput(id: "KEY_SOURCE", name: "Source"),
            TVInput(id: "KEY_HDMI1", name: "HDMI 1"),
            TVInput(id: "KEY_HDMI2", name: "HDMI 2"),
            TVInput(id: "KEY_HDMI3", name: "HDMI 3"),
            TVInput(id: "KEY_HDMI4", name: "HDMI 4")
        ]
    }

    func launch(app: TVApp) async throws {
        guard transport != nil else { throw TVControlError.unreachable }
        try await appClient.launch(id: app.id)
        openedApp = app.id
    }

    /// These TVs report nothing by themselves. Each question is optional:
    /// some models have no answer to it.
    func readState() async -> TVLiveState? {
        guard transport != nil else { return nil }
        let generation = connectionGeneration
        guard let metadata = try? await fetchMetadata(),
              connectionGeneration == generation,
              // Another TV may have this address by now.
              resolvedDevice(from: metadata).id == device.id else { return nil }
        async let sound = soundReader.read(host: device.host)
        async let app = visibleApp()
        var state = TVLiveState()
        (state.volume, state.muted) = await sound
        state.foregroundAppID = await app
        if metadata.powerState != nil { state.powerState = metadata.isPoweredOff ? .off : .connected }
        return connectionGeneration == generation ? state : nil
    }

    /// The TV can't be asked what is open, only whether one app is.
    private func visibleApp() async -> String? {
        guard let openedApp, await appClient.isVisible(id: openedApp) else { return nil }
        return openedApp
    }

    private var appClient: SamsungAppClient {
        SamsungAppClient(host: device.host, port: Self.restPort, session: restSession)
    }

    func select(input: TVInput) async throws {
        try await sendKey(
            input.id,
            command: "Click"
        )
    }

    private func fetchMetadata() async throws -> SamsungTVMetadata {
        guard let url = URL(
            string:
                "http://\(TVEndpointAddress.urlHost(device.host)):\(Self.restPort)/api/v2/"
        ) else {
            throw TVControlError.invalidResponse
        }

        do {
            let (data, response) = try await restSession.data(
                for: URLRequest(url: url), atMost: 512_000
            )

            try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse, http.url == url else {
                throw TVControlError.invalidResponse
            }

            guard (200..<300).contains(http.statusCode) else {
                throw TVControlError.rejected(
                    status: http.statusCode,
                    message:
                        "Samsung TV rejected the metadata request."
                )
            }

            return try SamsungTVMetadata.parse(
                data: data
            )
        } catch let error as TVControlError {
            throw error
        } catch {
            if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                throw CancellationError()
            }
            if error is URLError { throw TVControlError.unreachable }
            throw TVControlError.invalidResponse
        }
    }

    private func resolvedDevice(
        from metadata: SamsungTVMetadata
    ) -> TVDevice {
        let manualID = "samsung-\(device.host)"
        let resolvedID: String

        if let stableID = metadata.stableID,
           !stableID.isEmpty {
            resolvedID =
                "samsung-\(stableID.lowercased())"
        } else {
            resolvedID = device.id
        }

        var aliases = device.discoveryAliases

        if device.id != manualID,
           device.id != resolvedID {
            aliases.insert(device.id)
        }

        return TVDevice(
            id: resolvedID,
            name: metadata.name ?? "Samsung TV",
            platform: .samsung,
            host: device.host,
            port: Self.securePort,
            roomName: device.roomName,
            discoveryIDs:
                aliases.isEmpty ? nil : aliases,
            capabilities: [
                .directionalNavigation,
                .nativePressRelease,
                .touchpad,
                .keyboard,
                .power,
                .volume,
                .mute,
                .inputSelection,
                .appLaunching,
                .playback,
                .channels
            ],
            macAddresses: metadata.macAddresses
        )
    }

    private func remoteURL(
        token: String?
    ) throws -> URL {
        guard var components = URLComponents(string:
            "wss://\(TVEndpointAddress.urlHost(device.host)):\(device.port ?? Self.securePort)") else {
            throw TVControlError.invalidResponse
        }
        components.path =
            "/api/v2/channels/samsung.remote.control"

        var queryItems = [
            URLQueryItem(
                name: "name",
                value: Data(
                    Self.appName.utf8
                ).base64EncodedString()
            )
        ]

        if let token,
           !token.isEmpty {
            queryItems.append(
                URLQueryItem(
                    name: "token",
                    value: token
                )
            )
        }

        components.queryItems = queryItems

        guard let url = components.url else {
            throw TVControlError.invalidResponse
        }

        return url
    }

    private func sendKey(
        _ key: String,
        command: String
    ) async throws {
        try await sendJSON(keyMessage(key, command: command))
    }

    private func keyMessage(_ key: String, command: String) -> [String: Any] {
        [
            "method": "ms.remote.control",
            "params": [
                "Cmd": command,
                "DataOfCmd": key,
                "Option": "false",
                "TypeOfRemote": "SendRemoteKey"
            ]
        ]
    }

    private func sendJSON(
        _ object: [String: Any]
    ) async throws {
        guard let transport else {
            throw TVControlError.unreachable
        }

        try await transport.sendJSONObject(
            object
        )
    }

    private func parseEnvelope(
        _ data: Data
    ) throws -> SamsungWebSocketEnvelope {
        guard let root = try? JSONSerialization.jsonObject(
            with: data
        ) as? [String: Any] else {
            throw TVControlError.invalidResponse
        }

        let event = root["event"] as? String
        let eventData = root["data"] as? [String: Any]
        let token = eventData?["token"] as? String

        return SamsungWebSocketEnvelope(
            event: event,
            token: token
        )
    }

    static func key(
        for command: RemoteCommand
    ) throws -> String {
        switch command {
        case .power: return "KEY_POWER"
        case .up: return "KEY_UP"
        case .down: return "KEY_DOWN"
        case .left: return "KEY_LEFT"
        case .right: return "KEY_RIGHT"
        case .select: return "KEY_ENTER"
        case .back: return "KEY_RETURN"
        case .home: return "KEY_HOME"
        case .volumeUp: return "KEY_VOLUP"
        case .volumeDown: return "KEY_VOLDOWN"
        case .mute: return "KEY_MUTE"
        case .rewind: return "KEY_REWIND"
        case .play: return "KEY_PLAY"
        case .pause: return "KEY_PAUSE"
        case .fastForward: return "KEY_FF"
        case .channelUp: return "KEY_CHUP"
        case .channelDown: return "KEY_CHDOWN"
        case .menu: return "KEY_MENU"
        case .guide: return "KEY_GUIDE"
        case .info: return "KEY_INFO"
        case .digit0, .digit1, .digit2, .digit3, .digit4,
             .digit5, .digit6, .digit7, .digit8, .digit9:
            return "KEY_\(command.digit ?? 0)"
        }
    }
}

private struct SamsungCredential: Codable {
    let token: String
}

private struct SamsungWebSocketEnvelope {
    let event: String?
    let token: String?
}

private struct SamsungTVMetadata {
    let stableID: String?
    let name: String?
    let os: String?
    let powerState: String?
    let macAddresses: [String]?

    var isPoweredOff: Bool {
        guard let powerState else { return false }

        return [
            "off",
            "standby"
        ].contains(
            powerState.lowercased()
        )
    }

    static func parse(
        data: Data
    ) throws -> SamsungTVMetadata {
        guard let root = try? JSONSerialization.jsonObject(
            with: data
        ) as? [String: Any],
        let device = root["device"] as? [String: Any] else {
            throw TVControlError.invalidResponse
        }

        let os = device["OS"] as? String
        guard os?.lowercased().contains("tizen") == true else {
            throw TVControlError.invalidResponse
        }

        let rawName = device["name"] as? String
        let name =
            rawName?.removingPercentEncoding ??
            rawName

        let stableID = ["id", "duid", "udn"].compactMap { key in
            (device[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        }.first { !$0.isEmpty && $0.count <= 256 }

        return SamsungTVMetadata(
            stableID: stableID,
            name: name,
            os: os,
            powerState: device["PowerState"] as? String,
            macAddresses: TVMACAddress.normalized([device["wifiMac"] as? String].compactMap { $0 })
        )
    }
}

// Metadata is a local unauthenticated identity probe, never a browser.
private final class SamsungMetadataRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

import Foundation
import Security

@MainActor
final class LGWebOSAdapter: NSObject, TVControlling {
    private(set) var device: TVDevice
    var onStage: ((TVConnectionStage) -> Void)?
    private let expectedIdentity: String?

    private static let securePort = 3001

    private let trustDelegate: LocalTVTrust
    private let eventEmitter = TVAdapterEventEmitter()
    /// Lets tests stand in for the TV without a network.
    var makeTransport: ((URL) -> JSONWebSocketTransport)?
    private(set) var liveState = TVLiveState()
    var isOpen: Bool { transport?.isOpen == true }
    private var liveSubscriptionTask: Task<Void, Never>?
    private var activeSubscriptions: [String: LGStateSubscription] = [:]
    /// Subscriptions already tried a second time on this connection.
    private var renewedSubscriptions: Set<LGStateSubscription> = []
    /// How long a TV that is still starting gets before that second try.
    var renewalDelay: TimeInterval = 10
    private var pointerMotion = LGPointerMotion()
    private var pointerMoveTask: Task<Void, Never>?

    private var transport: JSONWebSocketTransport?
    private var connectionGeneration = 0
    private var pointerSession: URLSession?
    private var pointerTask: (any JSONWebSocketChannel)?
    /// For tests, which bring their own arrow-key connection.
    var makePointer: ((URL) -> any JSONWebSocketChannel)?
    private var pointerReaderTask: Task<Void, Never>?
    private var pointerPingTask: Task<Void, Never>?
    private var requestCounter = 0
    private var turnedOffAt: TimeInterval?
    /// The connection that is showing a code on the TV. The code only works
    /// on that same connection.
    private weak var codeTransport: JSONWebSocketTransport?

    static let codeMessage = "Enter the code shown on your LG TV."

    /// Called when the TV asks its viewer to allow Orbit. A saved pairing
    /// doesn't rule that out: the TV may have forgotten it.
    var onApprovalPrompt: (() -> Void)?

    var events: AsyncStream<TVAdapterEvent> {
        eventEmitter.stream
    }

    static func hasStoredCredential(
        for device: TVDevice
    ) -> Bool {
        let candidateIDs =
            [device.id] +
            Array(device.discoveryAliases)

        return candidateIDs.contains { deviceID in
            (try? PairingCredentialStore.load(
                LGCredential.self,
                platform: .lgWebOS,
                deviceID: deviceID
            )) != nil
        }
    }

    init(device: TVDevice, expectedIdentity: String? = nil) {
        self.device = device
        self.expectedIdentity = expectedIdentity
        self.trustDelegate = LocalTVTrust(
            host: device.host
        )
    }

    func identify() async throws -> TVDevice {
        guard let url = URL(
            string:
                "wss://\(TVEndpointAddress.urlHost(device.host)):\(Self.securePort)"
        ) else {
            throw TVControlError.invalidResponse
        }

        let configuration =
            URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 5
        configuration.timeoutIntervalForResource = 8
        configuration.waitsForConnectivity = false

        let probe = makeTransport?(url) ?? JSONWebSocketTransport(
            url: url,
            configuration: configuration,
            delegate: trustDelegate
        )
        probe.start()
        defer { probe.disconnect() }

        try await probe.sendJSONObject([
            "id": "orbit_hello",
            "type": "hello",
            "payload": [:]
        ], timeout: 5)

        let data = try await probe.nextEvent(
            timeout: 5
        )
        let root = try decode(data)

        guard root["type"] as? String == "hello",
              let payload =
                root["payload"] as? [String: Any],
              let rawUUID =
                payload["deviceUUID"] as? String else {
            throw TVControlError.invalidResponse
        }

        let uuid = rawUUID
            .trimmingCharacters(
                in: .whitespacesAndNewlines
            )
            .lowercased()

        guard !uuid.isEmpty else {
            throw TVControlError.invalidResponse
        }

        let resolvedID = "lg-\(uuid)"
        let manualID = "lg-\(device.host)"
        var aliases = device.discoveryAliases

        if device.id != manualID,
           device.id != resolvedID {
            aliases.insert(device.id)
        }

        return TVDevice(
            id: resolvedID,
            name: device.name,
            platform: .lgWebOS,
            host: device.host,
            port: Self.securePort,
            roomName: device.roomName,
            discoveryIDs:
                aliases.isEmpty ? nil : aliases,
            capabilities:
                device.capabilities
        )
    }

    func connect() async throws -> TVConnectionInfo {
        await disconnect()
        try Task.checkCancellation()
        let generation = connectionGeneration
        // Another TV may have this address now, so first ask who it is.
        trustDelegate.expect(key: nil)
        do {
            let identified = try await identify()
            try checkConnection(generation)
            onStage?(.network)
            if let expectedIdentity, identified.id != expectedIdentity {
                throw TVControlError.otherDevice
            }
            device = identified
            onStage?(.identity)

            let registered = try await connect(
                using: "wss",
                port: Self.securePort
            )

            try checkConnection(generation)
            guard registered else {
                device.capabilities = Self.capabilities
                return TVConnectionInfo(
                    state: .connecting,
                    capabilities: Self.capabilities,
                    pairingRequirement: .pin(length: Self.longestCode, message: Self.codeMessage)
                )
            }
            return try await finishConnecting(generation: generation)
        } catch {
            if connectionGeneration == generation { await disconnect() }
            throw trustDelegate.refusal(.lgWebOS, deviceID: device.id) ?? error
        }
    }

    private static let capabilities: Set<TVCapability> = [
        .directionalNavigation, .touchpad, .keyboard, .power, .volume, .mute,
        .inputSelection, .appLaunching, .playback, .channels
    ]

    /// Optional metadata and subscriptions must not delay the remote.
    private func finishConnecting(generation: Int) async throws -> TVConnectionInfo {
        device.capabilities = Self.capabilities
        try await connectPointerSocket(generation: generation)
        try checkConnection(generation)
        startLiveSubscriptions(generation: generation)
        trustDelegate.remember(.lgWebOS, deviceID: device.id)
        return TVConnectionInfo(
            state: .connected,
            capabilities: Self.capabilities,
            pairingRequirement: .none
        )
    }

    // MARK: Pairing with a code

    /// LG doesn't say how long its codes are, so shorter ones are accepted.
    static let longestCode = 8

    static func validCode(_ code: String) -> Bool {
        (3...longestCode).contains(code.utf8.count) && code.utf8.allSatisfy { (48...57).contains($0) }
    }

    /// A used or expired code can't be tried again, so this asks the TV for a
    /// new one when the old connection is gone.
    func pairingRequirement() async throws -> TVPairingRequirement {
        if let codeTransport, codeTransport === transport, codeTransport.isOpen {
            return .pin(length: Self.longestCode, message: Self.codeMessage)
        }
        if transport?.isOpen == true { return .none }
        let requirement = try await connect().pairingRequirement
        if case .none = requirement {
            // Allowed without a code this time. The pairing is saved, so a
            // normal connection picks it up.
            await disconnect()
            throw TVControlError.permissionDenied("Your TV is paired. Close this and tap Reconnect.")
        }
        return requirement
    }

    func pair(using response: TVPairingResponse) async throws {
        guard case .pin(let code) = response, Self.validCode(code) else {
            throw TVControlError.rejected(status: nil, message: "Enter the digits shown on your TV.")
        }
        guard let transport, transport === codeTransport, transport.isOpen else {
            throw TVControlError.permissionDenied("The code expired. Tap Try Again for a new one.")
        }
        let generation = connectionGeneration
        codeTransport = nil
        do {
            try await submit(code: code, on: transport)
            try checkConnection(generation)
            _ = try await finishConnecting(generation: generation)
        } catch {
            if connectionGeneration == generation { await disconnect() }
            throw trustDelegate.refusal(.lgWebOS, deviceID: device.id) ?? error
        }
    }

    /// The answer arrives as the reply to the first registration message, and
    /// a wrong code as an error to either message.
    private func submit(code: String, on transport: JSONWebSocketTransport) async throws {
        let id = "orbit_pin"
        try await transport.sendJSONObject([
            "type": "request", "id": id, "uri": "ssap://pairing/setPin", "payload": ["pin": code]
        ], timeout: 5)
        let deadline = ProcessInfo.processInfo.systemUptime + 15
        while ProcessInfo.processInfo.systemUptime < deadline {
            let root: [String: Any]
            do {
                root = try decode(try await transport.nextEvent(
                    timeout: max(0.01, deadline - ProcessInfo.processInfo.systemUptime)
                ))
            } catch {
                if error is CancellationError || Task.isCancelled || self.transport !== transport {
                    throw CancellationError()
                }
                throw TVControlError.permissionDenied("Your TV didn’t accept the code in time. Tap Try Again for a new one.")
            }
            try Task.checkCancellation()
            guard self.transport === transport else { throw CancellationError() }
            switch LGRegistrationEvent.codeReply(root, requestID: id) {
            case .registered(let key?):
                try acceptRegistration(key: key, replacing: nil, on: transport)
                return
            case .registered(nil):
                throw TVControlError.invalidResponse
            case .denied:
                throw TVControlError.permissionDenied("That code didn’t match. Tap Try Again for a new one.")
            case .busy:
                throw TVControlError.permissionDenied(
                    "Your TV isn’t accepting new remotes right now. Wait a minute, then tap Try Again."
                )
            case .ignore, .prompt, .pin:
                continue
            }
        }
        throw TVControlError.permissionDenied("Your TV didn’t accept the code in time. Tap Try Again for a new one.")
    }

    private func acceptRegistration(
        key: String, replacing saved: String?, on transport: JSONWebSocketTransport
    ) throws {
        if key != saved {
            try PairingCredentialStore.save(
                LGCredential(clientKey: key), platform: .lgWebOS, deviceID: device.id
            )
        }
        let connectedDeviceID = device.id
        transport.onEvent = { [weak self, weak transport] data in
            guard let self, let transport, self.transport === transport else { return }
            self.routeLiveEvent(data, connectedDeviceID: connectedDeviceID)
        }
    }

    private func checkConnection(_ generation: Int) throws {
        try Task.checkCancellation()
        guard connectionGeneration == generation else { throw CancellationError() }
    }

    func disconnect() async {
        connectionGeneration += 1
        turnedOffAt = nil
        codeTransport = nil
        liveSubscriptionTask?.cancel()
        liveSubscriptionTask = nil
        activeSubscriptions.removeAll()
        renewedSubscriptions.removeAll()
        pointerMoveTask?.cancel()
        pointerMoveTask = nil
        pointerMotion = LGPointerMotion()
        liveState = TVLiveState()
        pointerPingTask?.cancel()
        pointerPingTask = nil

        pointerReaderTask?.cancel()
        pointerReaderTask = nil

        pointerTask?.cancel(
            with: .normalClosure,
            reason: nil
        )
        pointerTask = nil

        pointerSession?.invalidateAndCancel()
        pointerSession = nil

        transport?.disconnect()
        transport = nil
    }

    func send(_ command: RemoteCommand) async throws {
        switch command {
        case .power:
            if liveState.powerState == .off {
                try await turnOn()
            } else {
                try await turnOff()
            }

        default:
            try await sendPointerButton(
                try Self.pointerButton(
                    for: command
                )
            )
        }
    }

    /// Many TVs hang up while turning off instead of answering, so a closed
    /// connection right after the request means it worked.
    private func turnOff() async throws {
        guard let transport, transport.isOpen else {
            throw TVControlError.unreachable
        }
        turnedOffAt = ProcessInfo.processInfo.systemUptime
        do {
            _ = try await request(uri: "ssap://system/turnOff")
        } catch TVControlError.unreachable where !transport.isOpen {
            return
        } catch {
            turnedOffAt = nil
            throw error
        }
    }

    /// For a TV in standby that still answers. Asking it to turn off again
    /// would do nothing on some TVs. Those without this request need the same
    /// wake-up message as a TV that is fully off.
    private func turnOn() async throws {
        do {
            _ = try await request(uri: "ssap://system/turnOn")
        } catch TVControlError.rejected {
            guard await TVWakeOnLAN.shared.wake(addresses: device.wakeAddresses) == .sent else {
                throw TVControlError.rejected(
                    status: nil,
                    message: "Turn on your TV with its own remote. Orbit is ready when it’s on."
                )
            }
        }
    }

    /// Losing the connection is expected just after turning the TV off.
    static func closeMessage(_ fallback: String?, turnedOffAt: TimeInterval?, now: TimeInterval) -> String? {
        guard let turnedOffAt, now - turnedOffAt < 15 else { return fallback }
        return "Your TV is turning off. Orbit will reconnect when it’s back on."
    }

    private func reportClose(_ message: String?) {
        eventEmitter.yield(.disconnected(message: Self.closeMessage(
            message, turnedOffAt: turnedOffAt, now: ProcessInfo.processInfo.systemUptime
        )))
    }

    func send(text: String) async throws {
        guard !text.isEmpty else { return }

        do {
            _ = try await request(
                uri:
                    "ssap://com.webos.service.ime/insertText",
                payload: [
                    "text": text,
                    "replace": 0
                ]
            )
        } catch TVControlError.rejected {
            throw TVControlError.rejected(
                status: nil,
                message: "Your TV didn’t take the text. Open a text box on it first, then try again."
            )
        }
    }

    func apps() async throws -> [TVApp] {
        if let apps = liveState.apps { return apps }
        let payload = try await request(
            uri:
                "ssap://com.webos.applicationManager/listLaunchPoints"
        )

        guard let launchPoints =
            payload["launchPoints"] as? [[String: Any]] else {
            return []
        }

        return launchPoints.compactMap { item in
            guard let id = item["id"] as? String else {
                return nil
            }

            return TVApp(
                id: id,
                name:
                    (item["title"] as? String) ??
                    id
            )
        }
        .sorted {
            $0.name.localizedCaseInsensitiveCompare(
                $1.name
            ) == .orderedAscending
        }
    }

    func inputs() async throws -> [TVInput] {
        if let inputs = liveState.inputs { return inputs }
        let payload = try await request(
            uri:
                "ssap://tv/getExternalInputList"
        )

        guard let devices =
            payload["devices"] as? [[String: Any]] else {
            return []
        }

        return devices.compactMap { item in
            guard let id = item["id"] as? String else {
                return nil
            }

            return TVInput(
                id: id,
                name:
                    (item["label"] as? String) ??
                    id
            )
        }
    }

    func launch(app: TVApp) async throws {
        _ = try await request(
            uri: "ssap://system.launcher/launch",
            payload: ["id": app.id]
        )
    }

    func select(input: TVInput) async throws {
        _ = try await request(
            uri: "ssap://tv/switchInput",
            payload: ["inputId": input.id]
        )
    }

    /// False when the TV is showing a code that has to be typed in first.
    private func connect(
        using scheme: String,
        port: Int
    ) async throws -> Bool {
        guard let url = URL(
            string:
                "\(scheme)://\(TVEndpointAddress.urlHost(device.host)):\(port)"
        ) else {
            throw TVControlError.invalidResponse
        }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 86_400
        configuration.waitsForConnectivity = false

        let credential = try? PairingCredentialStore.load(
            LGCredential.self,
            platform: .lgWebOS,
            deviceID: device.id
        )
        let usedStoredClientKey = credential?.clientKey != nil
        trustDelegate.expect(.lgWebOS, deviceID: device.id, hasPairing: usedStoredClientKey)

        let transport = makeTransport?(url) ?? JSONWebSocketTransport(
            url: url,
            configuration: configuration,
            delegate:
                scheme == "wss"
                ? trustDelegate
                : nil
        )

        self.transport = transport

        transport.onUnexpectedClose = {
            [weak self, weak transport] error in

            guard let self, let transport, self.transport === transport else { return }
            self.reportClose(error?.localizedDescription)
        }

        transport.start()

        try await transport.sendJSONObject(
            registrationMessage(
                clientKey: credential?.clientKey
            ), timeout: 5
        )

        var sawPrompt = false
        // A noisy socket cannot extend pairing indefinitely. A prompt may
        // extend a stored-key attempt once, but fresh pairing has one budget.
        let started = ProcessInfo.processInfo.systemUptime
        var deadline = started + (usedStoredClientKey ? 8 : 60)

        while ProcessInfo.processInfo.systemUptime < deadline {
            let data: Data
            do {
                data = try await transport.nextEvent(
                    timeout: max(0.01, deadline - ProcessInfo.processInfo.systemUptime)
                )
            } catch {
                if error is CancellationError || Task.isCancelled || self.transport !== transport {
                    throw CancellationError()
                }
                if sawPrompt {
                    throw TVControlError.permissionDenied("LG pairing timed out. Tap Reconnect and approve Orbit on the TV.")
                }
                throw error
            }
            try Task.checkCancellation()
            guard self.transport === transport else { throw CancellationError() }
            onStage?(.negotiation)

            switch LGRegistrationEvent.parse(try decode(data)) {
            case .ignore:
                continue
            case .prompt:
                if !sawPrompt {
                    sawPrompt = true
                    if usedStoredClientKey { deadline = started + 60 }
                    onApprovalPrompt?()
                }
            case .pin:
                codeTransport = transport
                return false
            case .registered(let clientKey):
                // Some TVs accept a saved pairing without repeating its key.
                guard let key = clientKey ?? credential?.clientKey else {
                    throw TVControlError.invalidResponse
                }
                try acceptRegistration(key: key, replacing: credential?.clientKey, on: transport)
                return true
            case .busy:
                // Says nothing about the pairing, so a saved one is kept and
                // tried again. A first pairing waits for the user instead: more
                // requests would keep the TV refusing.
                if usedStoredClientKey {
                    throw TVControlError.rejected(status: 503, message: Self.notReady)
                }
                throw TVControlError.permissionDenied(
                    "Your TV isn’t accepting new remotes right now. Wait a minute, then tap Reconnect."
                )
            case .denied(let authorizationFailure):
                if authorizationFailure, usedStoredClientKey, !sawPrompt {
                    PairingCredentialStore.remove(platform: .lgWebOS, deviceID: device.id)
                    throw TVControlError.permissionDenied("LG TV no longer recognizes Orbit. Tap Reconnect and approve Orbit on the TV.")
                }
                if authorizationFailure || sawPrompt {
                    throw TVControlError.permissionDenied("LG TV declined the pairing request. Tap Reconnect to try again.")
                }
                throw TVControlError.invalidResponse
            }
        }

        throw TVControlError.permissionDenied(
            "Check your LG TV and accept the Orbit pairing prompt."
        )
    }

    // The paired TV can return either its secure or legacy pointer socket.
    // Never follow URLs to a different device, port, or protocol.
    static func validPointerURL(_ raw: String, host: String) -> URL? {
        guard let components = URLComponents(string: raw),
              let scheme = components.scheme?.lowercased(),
              let target = components.host,
              TVEndpointAddress.urlHost(target).lowercased() == TVEndpointAddress.urlHost(host).lowercased(),
              components.user == nil, components.password == nil, components.fragment == nil,
              (scheme == "wss" && components.port == 3001) ||
                (scheme == "ws" && components.port == 3000) else { return nil }
        return components.url
    }

    private static let notReady = "Your TV isn’t ready yet. Orbit will keep trying."

    private func connectPointerSocket(generation: Int) async throws {
        let payload: [String: Any]
        do {
            payload = try await request(
                uri:
                    "ssap://com.webos.service.networkinput/getPointerInputSocket"
            )
        } catch TVControlError.rejected {
            // Every TV has this. One that refuses it is usually still starting.
            throw TVControlError.rejected(status: 503, message: Self.notReady)
        }

        try checkConnection(generation)
        guard let socketPath =
            payload["socketPath"] as? String,
              let url = Self.validPointerURL(socketPath, host: device.host) else {
            throw TVControlError.invalidResponse
        }

        let task: any JSONWebSocketChannel
        if let makePointer {
            task = makePointer(url)
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 60
            configuration.timeoutIntervalForResource = 0
            configuration.waitsForConnectivity = false
            let session = URLSession(
                configuration: configuration,
                delegate: url.scheme == "wss" ? trustDelegate : nil,
                delegateQueue: nil
            )
            pointerSession = session
            task = URLSessionJSONWebSocketChannel(task: session.webSocketTask(with: url), atMost: TVMessageLimit.pointer)
        }
        pointerTask = task
        task.resume()

        pointerReaderTask = Task {
            @MainActor [weak self, weak task] in

            guard let task else {
                return
            }

            while !Task.isCancelled {
                do {
                    _ = try await task.receive()
                } catch {
                    guard !Task.isCancelled, let self,
                          self.pointerTask === task else {
                        return
                    }

                    self.pointerPingTask?.cancel()
                    self.pointerPingTask = nil
                    self.reportClose("LG TV’s navigation connection was interrupted.")
                    return
                }
            }
        }

        pointerPingTask = Task {
            @MainActor [weak self, weak task] in

            guard let task else {
                return
            }

            while !Task.isCancelled {
                do {
                    try await Task.sleep(
                        nanoseconds:
                            20_000_000_000
                    )
                    try Task.checkCancellation()
                    try await self?.sendPing(
                        on: task
                    )
                } catch is CancellationError {
                    return
                } catch {
                    guard let self,
                          self.pointerTask === task else {
                        return
                    }

                    self.pointerReaderTask?.cancel()
                    self.pointerReaderTask = nil
                    self.reportClose("LG TV’s navigation connection stopped responding.")
                    return
                }
            }
        }
    }

    private func sendPing(
        on task: any JSONWebSocketChannel
    ) async throws {
        let gate = AdapterCallbackGate<Void>()
        try await gate.wait {
            gate.fail(after: 10, with: TVControlError.unreachable)
            task.sendPing { error in
                if let error { gate.fail(error) } else { gate.succeed(()) }
            }
        }
    }

    private func startLiveSubscriptions(generation: Int) {
        liveSubscriptionTask?.cancel()
        liveSubscriptionTask = Task { @MainActor [weak self] in
            guard let self, let transport = self.transport else { return }
            for subscription in LGStateSubscription.allCases {
                guard !Task.isCancelled, self.connectionGeneration == generation,
                      self.transport === transport else { return }
                await self.subscribe(to: subscription, on: transport, generation: generation)
            }
            guard self.connectionGeneration == generation, !Task.isCancelled else { return }
            await self.refreshWakeAddressesIfAvailable(generation: generation)
            guard self.connectionGeneration == generation, !Task.isCancelled else { return }
            await self.refreshDeviceMetadataIfAvailable(generation: generation)
        }
    }

    private func subscribe(
        to subscription: LGStateSubscription, on transport: JSONWebSocketTransport, generation: Int
    ) async {
        requestCounter += 1
        let id = "orbit_live_\(requestCounter)"
        activeSubscriptions[id] = subscription
        do {
            try await transport.sendJSONObject([
                "type": "subscribe", "id": id, "uri": subscription.rawValue
            ], timeout: 2)
        } catch {
            guard connectionGeneration == generation else { return }
            activeSubscriptions.removeValue(forKey: id)
        }
    }

    /// A TV that has just started refuses some of these at first. One more
    /// try, unless it said that Orbit may not or that it doesn't have it.
    private func renew(_ subscription: LGStateSubscription, after error: String) {
        guard !["401", "403", "404"].contains(where: error.contains),
              renewedSubscriptions.insert(subscription).inserted, let transport else { return }
        let generation = connectionGeneration
        Task { @MainActor [weak self, weak transport, renewalDelay] in
            try? await Task.sleep(nanoseconds: UInt64(renewalDelay * 1_000_000_000))
            guard let self, let transport, self.connectionGeneration == generation,
                  self.transport === transport else { return }
            await self.subscribe(to: subscription, on: transport, generation: generation)
        }
    }

    private func routeLiveEvent(_ data: Data, connectedDeviceID: String) {
        guard let root = try? decode(data) else { return }
        let id = root["id"] as? String
        if let id, id.hasPrefix("orbit_live_") {
            guard let subscription = activeSubscriptions[id] else { return }
            let payload = root["payload"] as? [String: Any] ?? [:]
            if root["type"] as? String == "error" || payload["returnValue"] as? Bool == false {
                // A denied optional subscription is not revoked pairing.
                activeSubscriptions.removeValue(forKey: id)
                renew(subscription, after: root["error"] as? String ?? "")
                // If support disappears mid-session, do not retain stale
                // app/input caches or audio data as if still subscribed.
                if LGStateReducer.clear(subscription, state: &liveState) {
                    eventEmitter.yield(.liveStateChanged(liveState))
                }
                return
            }
            guard LGStateReducer.apply(subscription, payload: payload, to: &liveState) else { return }
            eventEmitter.yield(.liveStateChanged(liveState))
            return
        }

        // Only a registration-level authorization failure is evidence that
        // the client key is invalid. Uncorrelated request errors are not.
        guard LGRegistrationEvent.parse(root) == .denied(authorizationFailure: true) else { return }
        liveSubscriptionTask?.cancel()
        activeSubscriptions.removeAll()
        PairingCredentialStore.remove(platform: .lgWebOS, deviceID: connectedDeviceID)
        eventEmitter.yield(.pairingRevoked(message: "Your LG TV removed Orbit. Tap Reconnect, then choose Allow on the TV."))
    }

    private func refreshWakeAddressesIfAvailable(generation: Int) async {
        guard let payload = try? await request(
            uri: "ssap://com.webos.service.connectionmanager/getinfo"
        ), connectionGeneration == generation, !Task.isCancelled,
           let addresses = TVMACAddress.lgConnectionAddresses(payload) else { return }
        device.macAddresses = addresses
        eventEmitter.yield(.macAddressesChanged(addresses))
    }

    private func refreshDeviceMetadataIfAvailable(generation: Int) async {
        guard let payload = try? await request(
            uri:
                "ssap://com.webos.service.update/getCurrentSWInformation"
        ) else {
            return
        }

        guard connectionGeneration == generation, !Task.isCancelled else { return }
        if let modelName =
                payload["model_name"] as? String,
           device.name == "LG TV",
           !modelName.isEmpty {
            device.name = "LG \(modelName)"
        }
    }

    private func request(
        uri: String,
        payload: [String: Any]? = nil
    ) async throws -> [String: Any] {
        guard let transport else {
            throw TVControlError.unreachable
        }

        requestCounter += 1
        let id = "orbit_\(requestCounter)"

        var object: [String: Any] = [
            "type": "request",
            "id": id,
            "uri": uri
        ]

        if let payload {
            object["payload"] = payload
        }

        let data = try await transport.requestJSONObject(
            object,
            id: id,
            timeout: 8
        )
        try Task.checkCancellation()
        guard self.transport === transport else { throw CancellationError() }
        let response = try decode(data)

        if response["type"] as? String == "error" {
            let message =
                response["error"] as? String ??
                ""
            let lowered = message.lowercased()

            if lowered.contains("401") ||
                lowered.contains("403") ||
                lowered.contains("unauthorized") {
                OrbitDiagnostics.shared.recordVendorFailure(
                    platform: "lg_webos",
                    category: "permission_denied"
                )
                throw TVControlError.permissionDenied(
                    "LG TV denied that request. Reconnect Orbit and accept any permission prompt shown on the TV."
                )
            }

            OrbitDiagnostics.shared.recordVendorFailure(
                platform: "lg_webos",
                category: "request_rejected"
            )
            throw TVControlError.rejected(
                status: nil,
                message:
                    "LG TV rejected that request. Try again."
            )
        }

        let result = (response["payload"] as? [String: Any]) ?? [:]
        if result["returnValue"] as? Bool == false {
            throw TVControlError.rejected(status: nil, message: "LG TV rejected that request. Try again.")
        }
        return result
    }

    /// Moves the TV's own pointer. For a pointer pad, which Orbit doesn't
    /// show yet: Swipe steps through the TV's menus instead.
    func movePointer(dx: Double, dy: Double) {
        guard pointerTask != nil else { return }
        pointerMotion.add(dx: dx, dy: dy)
        guard pointerMoveTask == nil else { return }
        pointerMoveTask = Task { @MainActor [weak self] in
            while !Task.isCancelled, let self, let step = self.pointerMotion.next() {
                do {
                    try await self.sendPointerMessage(LGPointerMotion.message(dx: step.dx, dy: step.dy))
                } catch { break }
            }
            if !Task.isCancelled { self?.pointerMoveTask = nil }
        }
    }

    func clickPointer() async throws {
        await pointerMoveTask?.value
        try await sendPointerMessage("type:click\n\n")
    }

    private func sendPointerButton(_ name: String) async throws {
        try await sendPointerMessage("type:button\nname:\(name)\n\n")
    }

    private func sendPointerMessage(_ message: String) async throws {
        guard let task = pointerTask else {
            throw TVControlError.unreachable
        }

        do {
            let gate = AdapterCallbackGate<Void>()
            try await gate.wait {
                gate.fail(after: 3, with: TVControlError.unreachable)
                task.send(.string(message)) { error in
                    if let error { gate.fail(error) } else { gate.succeed(()) }
                }
            }
            try Task.checkCancellation()
            guard pointerTask === task else { throw CancellationError() }
        } catch {
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
            if pointerTask === task {
                reportClose("LG TV’s navigation connection was interrupted.")
            }

            throw TVControlError.unreachable
        }
    }

    static func pointerButton(
        for command: RemoteCommand
    ) throws -> String {
        switch command {
        case .power:
            throw TVControlError.unsupported
        case .up:
            return "UP"
        case .down:
            return "DOWN"
        case .left:
            return "LEFT"
        case .right:
            return "RIGHT"
        case .select:
            return "ENTER"
        case .back:
            return "BACK"
        case .home:
            return "HOME"
        case .volumeUp:
            return "VOLUMEUP"
        case .volumeDown:
            return "VOLUMEDOWN"
        case .mute:
            return "MUTE"
        case .rewind:
            return "REWIND"
        case .play:
            return "PLAY"
        case .pause:
            return "PAUSE"
        case .fastForward:
            return "FASTFORWARD"
        case .channelUp:
            return "CHANNELUP"
        case .channelDown:
            return "CHANNELDOWN"
        case .menu:
            return "MENU"
        case .guide:
            return "GUIDE"
        case .info:
            return "INFO"
        case .digit0, .digit1, .digit2, .digit3, .digit4,
             .digit5, .digit6, .digit7, .digit8, .digit9:
            return "\(command.digit ?? 0)"
        }
    }

    private func registrationMessage(
        clientKey: String?
    ) -> [String: Any] {
        var payload: [String: Any] = [
            "forcePairing": false,
            "pairingType": "PROMPT",
            "manifest": [
                "manifestVersion": 1,
                "permissions": [
                    "LAUNCH",
                    "LAUNCH_WEBAPP",
                    "APP_TO_APP",
                    "CLOSE",
                    "CONTROL_AUDIO",
                    "CONTROL_DISPLAY",
                    "CONTROL_INPUT_JOYSTICK",
                    "CONTROL_INPUT_MEDIA_PLAYBACK",
                    "CONTROL_INPUT_TV",
                    "CONTROL_POWER",
                    "READ_APP_STATUS",
                    "READ_CURRENT_CHANNEL",
                    "READ_INPUT_DEVICE_LIST",
                    "READ_NETWORK_STATE",
                    "READ_RUNNING_APPS",
                    "READ_TV_CHANNEL_LIST",
                    "READ_POWER_STATE",
                    "CONTROL_INPUT_TEXT",
                    "CONTROL_MOUSE_AND_KEYBOARD",
                    "READ_INSTALLED_APPS"
                ]
            ]
        ]

        if let clientKey,
           !clientKey.isEmpty {
            payload["client-key"] = clientKey
        }

        return [
            "type": "register",
            "id": "register_0",
            "payload": payload
        ]
    }

    private func decode(
        _ data: Data
    ) throws -> [String: Any] {
        guard let root = try? JSONSerialization.jsonObject(
            with: data
        ) as? [String: Any] else {
            throw TVControlError.invalidResponse
        }

        return root
    }
}

private struct LGCredential: Codable {
    let clientKey: String
}

// Correlate pairing responses to the registration request, not unrelated
// subscription/pointer events on the same socket.
enum LGRegistrationEvent: Equatable {
    case ignore
    case prompt
    case pin
    /// The key is missing when the TV accepts the saved one without repeating it.
    case registered(String?)
    /// The TV refuses for now, such as while it starts.
    case busy
    case denied(authorizationFailure: Bool)

    static func parse(_ root: [String: Any]) -> LGRegistrationEvent {
        guard root["id"] as? String == "register_0" else { return .ignore }
        let payload = root["payload"] as? [String: Any] ?? [:]
        switch root["type"] as? String {
        case "registered":
            guard let key = payload["client-key"] as? String, !key.isEmpty else { return .registered(nil) }
            guard key.utf8.count <= 4096 else { return .denied(authorizationFailure: false) }
            return .registered(key)
        case "response":
            if payload["returnValue"] as? Bool == false { return .denied(authorizationFailure: false) }
            switch (payload["pairingType"] as? String)?.uppercased() {
            case "PROMPT": return .prompt
            case "PIN": return .pin
            default: return .ignore
            }
        case "error":
            let message = (root["error"] as? String ?? "").lowercased()
            // Both seen from TVs that accept the same pairing moments later.
            if message.contains("too many") || message.contains("prevent registering") { return .busy }
            return .denied(authorizationFailure: message.contains("401") || message.contains("403") || message.contains("unauthorized"))
        default: return .ignore
        }
    }

    /// Reads replies after a code was sent. An error to the code itself means
    /// it was wrong.
    static func codeReply(_ root: [String: Any], requestID: String) -> LGRegistrationEvent {
        guard root["id"] as? String == requestID else { return parse(root) }
        let payload = root["payload"] as? [String: Any]
        if root["type"] as? String == "error" || payload?["returnValue"] as? Bool == false {
            return .denied(authorizationFailure: true)
        }
        return .ignore
    }
}

// Each subscription has its own request ID for the lifetime of one socket.
// Protocol endpoints cross-checked against aiowebostv; independently implemented.
enum LGStateSubscription: String, CaseIterable {
    case power = "ssap://com.webos.service.tvpower/power/getPowerState"
    case volume = "ssap://audio/getVolume"
    case mute = "ssap://audio/getStatus"
    case foreground = "ssap://com.webos.applicationManager/getForegroundAppInfo"
    case soundOutput = "ssap://com.webos.service.apiadapter/audio/getSoundOutput"
    case apps = "ssap://com.webos.applicationManager/listLaunchPoints"
    case inputs = "ssap://tv/getExternalInputList"
    case playback = "ssap://com.webos.media/getForegroundAppInfo"
}

/// Adds up finger movement while an earlier step is still on its way, so the
/// TV's pointer keeps up with the finger instead of trailing behind it.
struct LGPointerMotion {
    private var x = 0.0
    private var y = 0.0
    /// One step never jumps further than this.
    private static let longest = 100.0

    mutating func add(dx: Double, dy: Double) {
        guard dx.isFinite, dy.isFinite else { return }
        x += dx
        y += dy
    }

    /// The next whole step. Parts of a point wait for the next one.
    mutating func next() -> (dx: Int, dy: Int)? {
        let step = (dx: Int(min(max(x, -Self.longest), Self.longest)), dy: Int(min(max(y, -Self.longest), Self.longest)))
        guard step != (0, 0) else { return nil }
        x -= Double(step.dx)
        y -= Double(step.dy)
        return step
    }

    static func message(dx: Int, dy: Int) -> String { "type:move\ndx:\(dx)\ndy:\(dy)\ndown:0\n\n" }
}

enum LGStateReducer {
    /// An input shows as an app: "com.webos.app.hdmi1" is the input "HDMI_1".
    static func input(showing appID: String) -> String? {
        let prefix = "com.webos.app.hdmi"
        guard appID.hasPrefix(prefix), let number = Int(appID.dropFirst(prefix.count)),
              (1...8).contains(number) else { return nil }
        return "HDMI_\(number)"
    }

    static func clear(_ subscription: LGStateSubscription, state: inout TVLiveState) -> Bool {
        let previous = state
        switch subscription {
        case .power: state.powerState = nil
        // Volume and mute may be reported by two independent endpoints.
        case .volume: state.volume = nil
        case .mute: state.muted = nil
        case .foreground:
            state.foregroundAppID = nil
            state.inputID = nil
        case .playback: state.playback = nil
        case .soundOutput: state.soundOutput = nil
        case .apps: state.apps = nil
        case .inputs: state.inputs = nil
        }
        return state != previous
    }

    @discardableResult
    static func apply(_ subscription: LGStateSubscription, payload: [String: Any], to state: inout TVLiveState) -> Bool {
        let previous = state
        guard payload["returnValue"] as? Bool != false else { return false }
        switch subscription {
        case .power:
            // A TV says it is active until it is gone, and announces turning
            // off only here.
            let step = (payload["processing"] as? String)?.lowercased() ?? ""
            if ["power off", "active standby", "suspend"].contains(where: step.contains) {
                state.powerState = .off
                break
            }
            switch (payload["state"] as? String)?.lowercased() {
            case "active", "screen off": state.powerState = .connected
            case "power off", "suspend", "active standby": state.powerState = .off
            default: break
            }
        case .volume, .mute:
            let status = payload["volumeStatus"] as? [String: Any] ?? payload
            if let volume = status["volume"] as? Int, (0...100).contains(volume) {
                state.volume = volume
            }
            if let muted = (status["muteStatus"] ?? status["muted"] ?? status["mute"]) as? Bool {
                state.muted = muted
            }
        case .foreground:
            if let appID = payload["appId"] as? String {
                state.foregroundAppID = appID
                state.inputID = input(showing: appID)
            }
        case .playback:
            // An empty list means that nothing is playing.
            guard let items = payload["foregroundAppInfo"] as? [[String: Any]] else { break }
            let states = items.compactMap { ($0["playState"] as? String)?.lowercased() }
            if states.contains("playing") {
                state.playback = .playing
            } else if states.contains("paused") {
                state.playback = .paused
            } else {
                state.playback = .stopped
            }
        case .soundOutput:
            if let output = payload["soundOutput"] as? String { state.soundOutput = output }
        case .apps:
            if payload["change"] != nil || payload["changed"] != nil {
                state.apps = nil
            } else if let items = payload["launchPoints"] as? [[String: Any]] {
                state.apps = items.compactMap { item in
                    guard let id = item["id"] as? String, !id.isEmpty else { return nil }
                    return TVApp(id: id, name: item["title"] as? String ?? id)
                }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            }
        case .inputs:
            if let items = payload["devices"] as? [[String: Any]] {
                state.inputs = items.compactMap { item in
                    guard let id = item["id"] as? String, !id.isEmpty else { return nil }
                    return TVInput(id: id, name: item["label"] as? String ?? id)
                }
            }
        }
        return state != previous
    }
}

import Foundation
import CryptoKit
import Security
import CoreFoundation

// Beta. SmartCast TVs only: no soundbars and no vendor credentials. Protocol reference: raman325/vizaio (MIT).
struct SmartCastEnvelope {
    let items: [[String: Any]]

    init(data: Data, statusCode: Int) throws {
        if statusCode == 401 || statusCode == 403 {
            throw TVControlError.permissionDenied("Vizio pairing is required.")
        }
        guard (200..<300).contains(statusCode), data.count <= 512_000,
              let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let root = Self.normalize(raw) as? [String: Any],
              let status = root["status"] as? [String: Any],
              let result = status["result"] as? String else {
            throw TVControlError.invalidResponse
        }
        switch result.lowercased() {
        case "success": break
        case "requires_pairing", "pairing_denied":
            throw TVControlError.permissionDenied("Vizio pairing is required or was declined.")
        case "challenge_incorrect":
            throw TVControlError.rejected(
                status: nil,
                message: "That code didn’t match. Tap Try Again and enter the code on your TV. If it’s gone, close this and reconnect."
            )
        case "max_challenges_exceeded":
            throw TVControlError.rejected(
                status: nil, message: "Too many wrong codes. Close this, wait a minute, then reconnect."
            )
        default: throw TVControlError.rejected(status: nil, message: "The Vizio TV rejected the request.")
        }
        if let list = root["items"] {
            guard let list = list as? [[String: Any]] else { throw TVControlError.invalidResponse }
            items = list
        } else if let item = root["item"] {
            guard let item = item as? [String: Any] else { throw TVControlError.invalidResponse }
            items = [item]
        } else { items = [] }
    }

    private static func normalize(_ value: Any) -> Any {
        if let dict = value as? [String: Any] {
            var result: [String: Any] = [:]
            // Reject ambiguous case-folded keys by invalidating the map.
            for (key, value) in dict {
                let lower = key.lowercased()
                guard result[lower] == nil else { return [String: Any]() }
                result[lower] = normalize(value)
            }
            return result
        }
        if let list = value as? [Any] { return list.map { normalize($0) } }
        return value
    }

    func tvIdentity() throws -> (id: String, name: String) {
        guard let value = items.first?["value"] as? [String: Any],
              (value["settings_root"] as? String)?.lowercased() == "tv_settings",
              let system = value["system_info"] as? [String: Any],
              let rawSerial = system["serial_number"] as? String else {
            throw TVControlError.invalidResponse
        }
        let serial = rawSerial.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard (4...128).contains(serial.count),
              serial.contains(where: { $0 != "0" }),
              serial != "unknown", serial != "none", serial != "null" else {
            throw TVControlError.invalidResponse
        }
        let digest = SHA256.hash(data: Data(serial.utf8)).map { String(format: "%02x", $0) }.joined()
        let model = (value["model_name"] as? String) ?? (system["model_name"] as? String) ?? "Vizio TV"
        return ("vizio-" + digest, String(model.prefix(80)))
    }

    func pairingChallenge() throws -> SmartCastPairChallenge {
        guard let item = items.first,
              let kind = Self.integer(item["challenge_type"]),
              let token = Self.integer(item["pairing_req_token"]),
              kind >= 0, token >= 0 else { throw TVControlError.invalidResponse }
        return SmartCastPairChallenge(kind: kind, token: token)
    }

    func authToken() throws -> String {
        guard let token = items.first?["auth_token"] as? String,
              !token.isEmpty, token.utf8.count <= 1024,
              token.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw TVControlError.invalidResponse
        }
        return token
    }

    /// The TV's inputs. Each is named by its lowercase `cname`, the only form
    /// TVs accept when switching.
    func inputs() -> [SmartCastInput] {
        items.compactMap { item in
            guard let id = item["cname"] as? String, !id.isEmpty, id.utf8.count <= 64,
                  id.lowercased() != "current_input",
                  Self.isTrue(item["enabled"]) != false || Self.isTrue(item["visible"]) != false else { return nil }
            let custom = Self.text(item["value"])
            let names = [custom, item["name"] as? String].compactMap { $0 }.filter { !$0.isEmpty }
            return SmartCastInput(
                input: TVInput(id: id, name: String((names.first ?? id.uppercased()).prefix(80))),
                names: Set((names + [id]).map { $0.lowercased() })
            )
        }
    }

    /// The TV only switches when shown the number it gave for the current input.
    func currentInput() throws -> (name: String?, hash: Int) {
        guard let item = items.first(where: { ($0["cname"] as? String)?.lowercased() == "current_input" }),
              let hash = Self.integer(item["hashval"]) else { throw TVControlError.invalidResponse }
        return (Self.text(item["value"])?.lowercased(), hash)
    }

    /// One setting, such as the volume or whether the TV is on.
    func number(_ name: String) -> Int? {
        Self.integer(items.first { ($0["cname"] as? String)?.lowercased() == name }?["value"])
    }

    func isOn(_ name: String) -> Bool? {
        guard let value = items.first(where: { ($0["cname"] as? String)?.lowercased() == name })?["value"] else { return nil }
        if let text = value as? String {
            switch text.lowercased() {
            case "on", "true", "1": return true
            case "off", "false", "0": return false
            default: return nil
            }
        }
        return (value as? NSNumber)?.boolValue
    }

    private static func text(_ value: Any?) -> String? {
        value as? String ?? (value as? [String: Any])?["name"] as? String
    }

    private static func isTrue(_ value: Any?) -> Bool? {
        if let text = value as? String { return ["true", "1"].contains(text.lowercased()) }
        return (value as? NSNumber)?.boolValue
    }

    private static func integer(_ value: Any?) -> Int? {
        if let text = value as? String { return Int(text) }
        if let number = value as? NSNumber,
           CFGetTypeID(number) != CFBooleanGetTypeID() { return Int(number.stringValue) }
        return nil
    }
}

struct SmartCastInput: Equatable {
    let input: TVInput
    /// Everything the TV may call it, in lowercase.
    let names: Set<String>
}

struct SmartCastPairChallenge: Equatable {
    let kind: Int
    let token: Int
}

enum SmartCastWire {
    static let capabilities: Set<TVCapability> = [.directionalNavigation, .touchpad, .power, .volume, .mute, .playback, .channels, .inputSelection]

    static func validPIN(_ pin: String) -> Bool {
        pin.utf8.count == 4 && pin.utf8.allSatisfy { (48...57).contains($0) }
    }

    static func validHost(_ host: String) -> Bool { TVEndpointAddress.isPrivateIPv4(host) }

    static func key(_ command: RemoteCommand) throws -> [String: Any] {
        let code: (Int, Int)
        switch command {
        case .power: code = (11, 2)
        case .up: code = (3, 8)
        case .down: code = (3, 0)
        case .left: code = (3, 1)
        case .right: code = (3, 7)
        case .select: code = (3, 2)
        case .back: code = (4, 0)
        case .home: code = (4, 3)
        case .volumeUp: code = (5, 1)
        case .volumeDown: code = (5, 0)
        case .mute: code = (5, 4)
        case .play: code = (2, 3)
        case .pause: code = (2, 2)
        case .rewind: code = (2, 1)
        case .fastForward: code = (2, 0)
        case .channelUp: code = (8, 1)
        case .channelDown: code = (8, 0)
        case .menu, .guide, .info,
             .digit0, .digit1, .digit2, .digit3, .digit4,
             .digit5, .digit6, .digit7, .digit8, .digit9:
            throw TVControlError.unsupported
        }
        return press(code.0, code.1)
    }

    /// Says "off" or "on" instead of "the other one", so a repeated press
    /// can't undo the first.
    static func power(isOn: Bool) -> [String: Any] { press(11, isOn ? 0 : 1) }
    static func mute(isMuted: Bool) -> [String: Any] { press(5, isMuted ? 2 : 3) }

    private static func press(_ set: Int, _ code: Int) -> [String: Any] {
        ["KEYLIST": [["CODESET": set, "CODE": code, "ACTION": "KEYPRESS"]]]
    }
}

// Trust-on-first-use is limited to a numeric private IPv4 and the selected
// port. The first connection only reads public metadata; existing tokens
// are never sent until the remembered leaf fingerprint matches.
private final class SmartCastTrust: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let host: String
    let port: Int
    private let lock = NSLock()
    private var pin: String?

    init(host: String, port: Int) { self.host = host; self.port = port }
    #if DEBUG
    init(host: String, port: Int, testPin: String) { self.host = host; self.port = port; pin = testPin }
    #endif

    var fingerprint: String? {
        lock.lock(); defer { lock.unlock() }
        return pin
    }

    private func accept(_ fingerprint: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if let pin { return pin == fingerprint }
        pin = fingerprint
        return true
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              space.host == host, space.port == port, SmartCastWire.validHost(host),
              let trust = space.serverTrust,
              let certificate = SecTrustCopyCertificateChain(trust).flatMap({ ($0 as? [SecCertificate])?.first }) else {
            completionHandler(.cancelAuthenticationChallenge, nil); return
        }
        let fingerprint = SHA256.hash(data: SecCertificateCopyData(certificate) as Data).map { String(format: "%02x", $0) }.joined()
        guard accept(fingerprint) else { completionHandler(.cancelAuthenticationChallenge, nil); return }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private struct SmartCastCredential: Codable {
    let token: String
    let fingerprint: String
}

@MainActor
final class VizioSmartCastAdapter: TVControlling {
    private(set) var device: TVDevice
    var onStage: ((TVConnectionStage) -> Void)?
    private let expectedIdentity: String?
    private let emitter = TVAdapterEventEmitter()
    var events: AsyncStream<TVAdapterEvent> { emitter.stream }
    private var transport: TVRequestSession?
    private var trust: SmartCastTrust?
    private var credential: SmartCastCredential?
    private var challenge: SmartCastPairChallenge?
    private var installationID: String?
    private var generation = 0
    #if DEBUG
    /// Stands in for the secure connection and the certificate it showed.
    var makeTestSession: (() -> (session: URLSession, certificate: String))?
    #endif

    init(device: TVDevice, expectedIdentity: String? = nil) {
        self.device = device
        self.expectedIdentity = expectedIdentity
    }

    static func configuration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 3
        configuration.timeoutIntervalForResource = 6
        configuration.waitsForConnectivity = false
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.connectionProxyDictionary = [:]
        return configuration
    }

    static func probe(host: String) async -> TVDevice? {
        for port in [7345, 9000] {
            guard !Task.isCancelled else { return nil }
            guard await LocalTCPProbe.isReachable(host: host, port: UInt16(port), timeout: 0.6) else { continue }
            let adapter = VizioSmartCastAdapter(device: TVDevice(id: "vizio-\(host)", name: "Vizio TV", platform: .vizio, host: host, port: port))
            let result = try? await adapter.identify()
            await adapter.disconnect()
            if let result { return result }
        }
        return nil
    }

    func identify() async throws -> TVDevice {
        let host = device.host
        let port = device.port ?? 7345
        guard SmartCastWire.validHost(host), [7345, 9000].contains(port) else { throw TVControlError.invalidResponse }
        #if DEBUG
        if transport == nil, let test = makeTestSession?() {
            transport = TVRequestSession(test.session)
            trust = SmartCastTrust(host: host, port: port, testPin: test.certificate)
        }
        #endif
        if transport == nil {
            let delegate = SmartCastTrust(host: host, port: port)
            trust = delegate
            transport = TVRequestSession(
                URLSession(configuration: Self.configuration(), delegate: delegate, delegateQueue: nil)
            )
        }
        let identity = try await request("/state/device/deviceinfo").tvIdentity()
        onStage?(.network)
        if let expectedIdentity, expectedIdentity != identity.id { throw TVControlError.otherDevice }
        // A canonical candidate also has to match the actual device.
        if let candidate = TVReconnectIdentity.expectedID(for: device), candidate != identity.id { throw TVControlError.otherDevice }
        device.id = identity.id
        device.name = identity.name
        device.port = port
        device.capabilities = SmartCastWire.capabilities
        return device
    }

    func connect() async throws -> TVConnectionInfo {
        _ = try await identify()
        onStage?(.identity)
        if let saved = try PairingCredentialStore.load(SmartCastCredential.self, platform: .vizio, deviceID: device.id) {
            guard trust?.fingerprint == saved.fingerprint else {
                throw TVControlError.permissionDenied("The TV certificate changed. Forget the saved TV and pair again only if you recognize it.")
            }
            do {
                _ = try await request("/menu_native/dynamic/tv_settings", token: saved.token)
                credential = saved
                return TVConnectionInfo(
                    state: await isTVOn() == false ? .off : .connected, capabilities: device.capabilities
                )
            } catch let error as TVControlError {
                guard case .permissionDenied = error else { throw error }
                // The identity and prior pin both matched; require a fresh
                // user pairing instead of repeatedly sending a rejected token.
                PairingCredentialStore.remove(platform: .vizio, deviceID: device.id)
                credential = nil
                throw TVControlError.permissionDenied("Vizio pairing expired. Reconnect to pair again.")
            }
        }
        let id = try clientID()
        let envelope = try await request("/pairing/start", method: "PUT", body: ["DEVICE_ID": id, "DEVICE_NAME": "Orbit"])
        challenge = try envelope.pairingChallenge()
        return TVConnectionInfo(state: .connecting, capabilities: device.capabilities, pairingRequirement: try await pairingRequirement())
    }

    func pairingRequirement() async throws -> TVPairingRequirement {
        if credential != nil { return .none }
        guard challenge != nil else { throw TVControlError.unreachable }
        return .pin(length: 4, message: "Enter the 4-digit code shown on your Vizio TV.")
    }

    func pair(using response: TVPairingResponse) async throws {
        guard case .pin(let pin) = response, SmartCastWire.validPIN(pin),
              let challenge, let fingerprint = trust?.fingerprint else {
            throw TVControlError.rejected(status: nil, message: "Enter the four digits displayed on the TV.")
        }
        let envelope = try await request("/pairing/pair", method: "PUT", body: [
            "DEVICE_ID": try clientID(), "CHALLENGE_TYPE": challenge.kind,
            "PAIRING_REQ_TOKEN": challenge.token, "RESPONSE_VALUE": pin
        ])
        let token = try envelope.authToken()
        _ = try await request("/menu_native/dynamic/tv_settings", token: token)
        let saved = SmartCastCredential(token: token, fingerprint: fingerprint)
        try PairingCredentialStore.save(saved, platform: .vizio, deviceID: device.id)
        credential = saved
        self.challenge = nil
    }

    func disconnect() async {
        generation += 1
        transport?.close()
        transport = nil
        trust = nil
        credential = nil
        challenge = nil
        emitter.finish()
    }

    func send(_ command: RemoteCommand) async throws {
        var key = try SmartCastWire.key(command)
        if command == .power, let isOn = await isTVOn() {
            key = SmartCastWire.power(isOn: isOn)
        } else if command == .mute, let isMuted = await isTVMuted() {
            key = SmartCastWire.mute(isMuted: isMuted)
        }
        _ = try await authorized { try await self.request("/key_command/", method: "PUT", body: key, token: $0) }
    }

    var delivery: TVDelivery { .acknowledged }

    /// Each answer is optional. A refused one isn't a removed pairing.
    func readState() async -> TVLiveState? {
        guard let credential else { return nil }
        let epoch = generation
        var state = TVLiveState()
        guard let isOn = await isTVOn() else { return nil }
        state.powerState = isOn ? .connected : .off
        if isOn {
            state.volume = try? await request(Self.audioPath + "volume", token: credential.token).number("volume")
            state.muted = await isTVMuted()
            if let current = try? await request(Self.currentInputPath, token: credential.token).currentInput(),
               let inputs = try? await request(Self.inputsPath, token: credential.token).inputs() {
                state.inputID = inputs.first { $0.names.contains(current.name ?? "") }?.input.id
            }
        }
        return generation == epoch ? state : nil
    }

    private static let audioPath = "/menu_native/dynamic/tv_settings/audio/"

    private func isTVOn() async -> Bool? {
        try? await request("/state/device/power_mode").isOn("power_mode")
    }

    private func isTVMuted() async -> Bool? {
        guard let credential else { return nil }
        return try? await request(Self.audioPath + "mute", token: credential.token).isOn("mute")
    }

    func send(text: String) async throws { throw TVControlError.unsupported }
    func apps() async throws -> [TVApp] { [] }
    func launch(app: TVApp) async throws { throw TVControlError.unsupported }

    private static let inputsPath = "/menu_native/dynamic/tv_settings/devices/name_input"
    private static let currentInputPath = "/menu_native/dynamic/tv_settings/devices/current_input"

    func inputs() async throws -> [TVInput] {
        try await authorized { try await self.request(Self.inputsPath, token: $0).inputs().map(\.input) }
    }

    /// Asking for the input already showing makes the TV report a failure, so
    /// Orbit leaves it alone.
    func select(input: TVInput) async throws {
        try await authorized { token in
            guard let target = try await self.request(Self.inputsPath, token: token).inputs()
                .first(where: { $0.input.id == input.id }) else { throw TVControlError.unsupported }
            do {
                try await self.switchInput(to: target, token: token)
            } catch TVControlError.rejected {
                // The TV may have renewed the number in between.
                try await self.switchInput(to: target, token: token)
            }
        }
    }

    private func switchInput(to target: SmartCastInput, token: String) async throws {
        let current = try await request(Self.currentInputPath, token: token).currentInput()
        if let name = current.name, target.names.contains(name) { return }
        _ = try await request(Self.currentInputPath, method: "PUT", body: [
            "REQUEST": "MODIFY", "VALUE": target.input.id, "HASHVAL": current.hash
        ], token: token)
    }

    private func authorized<Value>(_ work: (String) async throws -> Value) async throws -> Value {
        guard let credential else { throw TVControlError.unreachable }
        do {
            return try await work(credential.token)
        } catch let error as TVControlError {
            if case .permissionDenied = error {
                self.credential = nil
                PairingCredentialStore.remove(platform: .vizio, deviceID: device.id)
                emitter.yield(.pairingRevoked(message: "Vizio pairing expired. Reconnect to pair again."))
            }
            throw error
        }
    }

    private func clientID() throws -> String {
        if let installationID { return installationID }
        let key = "vizio.installationID"
        if let existing = try KeychainStore.codable(String.self, for: key) {
            installationID = existing
            return existing
        }
        let created = UUID().uuidString.lowercased()
        try KeychainStore.setCodable(created, for: key)
        installationID = created
        return created
    }

    private func request(_ path: String, method: String = "GET", body: [String: Any]? = nil, token: String? = nil) async throws -> SmartCastEnvelope {
        guard let transport, let url = URL(string: "https://\(device.host):\(device.port ?? 7345)\(path)") else { throw TVControlError.invalidResponse }
        let epoch = generation
        var request = URLRequest(url: url)
        request.httpMethod = method
        if let token { request.setValue(token, forHTTPHeaderField: "AUTH") }
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response): (Data, URLResponse)
        do { (data, response) = try await transport.data(for: request, atMost: TVMessageLimit.message) }
        catch {
            try Task.checkCancellation()
            guard generation == epoch else { throw CancellationError() }
            throw TVControlError.transport("The Vizio TV could not be reached securely.")
        }
        try Task.checkCancellation()
        guard generation == epoch else { throw CancellationError() }
        guard let http = response as? HTTPURLResponse, http.url == url else { throw TVControlError.invalidResponse }
        return try SmartCastEnvelope(data: data, statusCode: http.statusCode)
    }
}

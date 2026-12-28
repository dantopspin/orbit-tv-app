import Foundation
import CryptoKit
import CoreFoundation

// JointSpace v1 public LAN endpoints only. The TV must provide a clear
// model, firmware and hardware serial; do not decrypt vendor identity
// fields, negotiate v6 pairing, or classify a TV from an open port.
struct JointSpaceV1Identity {
    let id: String
    let name: String

    static func parse(_ data: Data) throws -> Self {
        guard data.count <= 64_000,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let serial = root["serialnumber"] as? String,
              let model = root["model"] as? String,
              let software = root["softwareversion"] as? String,
              !software.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw TVControlError.invalidResponse
        }
        if let version = root["api_version"] {
            guard let info = version as? [String: Any],
                  let major = info["Major"] as? NSNumber,
                  CFGetTypeID(major) != CFBooleanGetTypeID(), major.stringValue == "1" else {
                throw TVControlError.unsupported
            }
        }
        let clearModel = model.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        // Narrow Philips retail model pattern, deliberately not a general
        // manufacturer-name or Vestel portal match.
        guard clearModel.range(of: #"^(1_)?[0-9]{2}P(FL|FH|FS|FT|HT|US|UH|UK|UF|ML|UL|UX|OLED)[0-9]{3,4}[A-Z]?(/[0-9]{2})?$"#,
                               options: .regularExpression) != nil else {
            throw TVControlError.invalidResponse
        }
        let clearSerial = serial.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard (6...64).contains(clearSerial.utf8.count),
              clearSerial.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || $0 == 45 }),
              clearSerial.contains(where: { $0 != "0" && $0 != "-" }),
              !["UNKNOWN", "UNAVAILABLE", "DEFAULT", "1234567890", "00000000"].contains(clearSerial) else {
            throw TVControlError.invalidResponse
        }
        let hash = SHA256.hash(data: Data(clearSerial.utf8)).map { String(format: "%02x", $0) }.joined()
        let name = (root["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return Self(id: "philips-" + hash, name: String((name.isEmpty ? clearModel : name).prefix(80)))
    }
}

enum JointSpaceV1Wire {
    static let essentialCapabilities: Set<TVCapability> = [
        .directionalNavigation, .touchpad, .power, .volume, .mute, .channels
    ]

    static func key(_ command: RemoteCommand) throws -> String {
        switch command {
        case .power: return "Standby"
        case .up: return "CursorUp"
        case .down: return "CursorDown"
        case .left: return "CursorLeft"
        case .right: return "CursorRight"
        case .select: return "Confirm"
        case .home: return "Home"
        case .back: return "Back"
        case .volumeUp: return "VolumeUp"
        case .volumeDown: return "VolumeDown"
        case .mute: return "Mute"
        case .channelUp: return "ChannelStepUp"
        case .channelDown: return "ChannelStepDown"
        case .play, .pause, .rewind, .fastForward: throw TVControlError.unsupported
        case .menu, .guide, .info,
             .digit0, .digit1, .digit2, .digit3, .digit4,
             .digit5, .digit6, .digit7, .digit8, .digit9:
            throw TVControlError.unsupported
        }
    }

    static func inputs(_ data: Data) throws -> [TVInput] {
        guard data.count <= 64_000,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              root.count <= 64 else { throw TVControlError.invalidResponse }
        return root.compactMap { id, value -> TVInput? in
            guard !id.isEmpty, id.utf8.count <= 64,
                  let entry = value as? [String: Any],
                  let name = entry["name"] as? String, !name.isEmpty, name.count <= 80 else { return nil }
            return TVInput(id: id, name: name)
        }.sorted { $0.id < $1.id }
    }

    /// The number as the TV shows it. One outside its own scale is nonsense.
    static func sound(_ data: Data) -> (volume: Int, muted: Bool)? {
        guard data.count <= 4096,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let current = root["current"] as? Int, let muted = root["muted"] as? Bool else { return nil }
        let lowest = root["min"] as? Int ?? 0
        let highest = root["max"] as? Int ?? 100
        guard lowest <= highest, (lowest...highest).contains(current) else { return nil }
        return (current, muted)
    }

    static func currentSource(_ data: Data) -> String? {
        guard data.count <= 4096,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = root["id"] as? String, !id.isEmpty, id.utf8.count <= 64 else { return nil }
        return id
    }

    // Older public v1 endpoints acknowledge writes with an empty JSON
    // object or literal “Ok”. A generic HTML portal page isn't an ack.
    static func validateAcknowledgement(_ data: Data) throws {
        guard data.count <= 4096,
              let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) else {
            throw TVControlError.invalidResponse
        }
        if text == "Ok" || text == "<html><head><title>Ok</title></head><body>Ok</body></html>" { return }
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], object.isEmpty { return }
        throw TVControlError.invalidResponse
    }
}

private final class JointSpaceNoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

@MainActor
final class PhilipsJointSpaceV1Adapter: TVControlling {
    private(set) var device: TVDevice
    var onStage: ((TVConnectionStage) -> Void)?
    private let expectedIdentity: String?
    private var requests: TVRequestSession?
    private let injectedSession: URLSession?
    private var generation = 0
    private var connected = false

    init(device: TVDevice, expectedIdentity: String? = nil, session: URLSession? = nil) {
        self.device = device
        self.expectedIdentity = expectedIdentity
        self.injectedSession = session
    }

    static func configuration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 2.5
        config.timeoutIntervalForResource = 4
        config.waitsForConnectivity = false
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.connectionProxyDictionary = [:]
        return config
    }

    private func activeSession() -> TVRequestSession {
        if let requests { return requests }
        let requests = injectedSession.map { TVRequestSession($0, isOwned: false) } ?? TVRequestSession(
            URLSession(configuration: Self.configuration(), delegate: JointSpaceNoRedirect(), delegateQueue: nil)
        )
        self.requests = requests
        return requests
    }

    static func probe(host: String) async -> TVDevice? {
        guard TVEndpointAddress.isPrivateIPv4(host), !Task.isCancelled,
              await LocalTCPProbe.isReachable(host: host, port: 1925, timeout: 0.5) else { return nil }
        let adapter = Self(device: TVDevice(id: "philips-\(host)", name: "Philips TV", platform: .philips, host: host, port: 1925))
        let result = try? await adapter.identify()
        await adapter.disconnect()
        return result
    }

    func identify() async throws -> TVDevice {
        let observed = try JointSpaceV1Identity.parse(await request("system"))
        onStage?(.network)
        if let expectedIdentity, observed.id != expectedIdentity { throw TVControlError.otherDevice }
        if let canonical = TVReconnectIdentity.expectedID(for: device), canonical != observed.id { throw TVControlError.otherDevice }
        var result = device
        result.id = observed.id
        result.name = observed.name
        result.port = 1925
        result.capabilities = JointSpaceV1Wire.essentialCapabilities
        return result
    }

    func connect() async throws -> TVConnectionInfo {
        let epoch = generation
        connected = false
        let identified = try await identify()
        try check(epoch)
        device = identified
        onStage?(.identity)

        // Optional v1 inputs: an absent or rejected source list never
        // prevents the essential remote from working.
        do {
            let inputs = try JointSpaceV1Wire.inputs(await request("sources"))
            try check(epoch)
            if !inputs.isEmpty { device.capabilities.insert(.inputSelection) }
        } catch {
            try check(epoch)
            if error is CancellationError { throw error }
        }
        connected = true
        return TVConnectionInfo(capabilities: device.capabilities)
    }

    func disconnect() async {
        generation += 1
        connected = false
        requests?.close()
        requests = nil
    }

    func send(_ command: RemoteCommand) async throws {
        let key = try JointSpaceV1Wire.key(command)
        // v1 has no credential proof or persistent control connection.
        // Re-check the live serial before every mutation. This favors
        // correctness over latency for the experimental adapter.
        let epoch = generation
        try await verifyConnectedIdentity()
        try check(epoch)
        try JointSpaceV1Wire.validateAcknowledgement(await request("input/key", body: ["key": key]))
    }

    var delivery: TVDelivery { .acknowledged }

    /// Says nothing about power: a TV on standby may answer or not.
    func readState() async -> TVLiveState? {
        guard connected, (try? await verifyConnectedIdentity()) != nil else { return nil }
        let epoch = generation
        var state = TVLiveState()
        if let sound = (try? await request("audio/volume")).flatMap(JointSpaceV1Wire.sound) {
            state.volume = sound.volume
            state.muted = sound.muted
        }
        state.inputID = (try? await request("sources/current")).flatMap(JointSpaceV1Wire.currentSource)
        return generation == epoch ? state : nil
    }

    func send(text: String) async throws { throw TVControlError.unsupported }
    func apps() async throws -> [TVApp] { [] }
    func launch(app: TVApp) async throws { throw TVControlError.unsupported }

    func inputs() async throws -> [TVInput] {
        try await verifyConnectedIdentity()
        let epoch = generation
        let inputs = try JointSpaceV1Wire.inputs(await request("sources"))
        try check(epoch)
        return inputs
    }

    func select(input: TVInput) async throws {
        let epoch = generation
        let inputs = try await inputs()
        try check(epoch)
        guard inputs.contains(where: { $0.id == input.id }) else { throw TVControlError.unsupported }
        try await verifyConnectedIdentity()
        try check(epoch)
        try JointSpaceV1Wire.validateAcknowledgement(await request("sources/current", body: ["id": input.id]))
    }

    private func verifyConnectedIdentity() async throws {
        let epoch = generation
        guard connected else { throw TVControlError.unreachable }
        let data = try await request("system")
        try check(epoch)
        // An unreadable answer stops this press, but isn't another device.
        let observed = try JointSpaceV1Identity.parse(data)
        guard connected, observed.id == device.id else {
            connected = false
            throw TVControlError.otherDevice
        }
    }

    private func check(_ epoch: Int) throws {
        try Task.checkCancellation()
        guard epoch == generation else { throw CancellationError() }
    }

    private func request(_ path: String, body: [String: String]? = nil) async throws -> Data {
        let epoch = generation
        try check(epoch)
        guard TVEndpointAddress.isPrivateIPv4(device.host),
              ["system", "sources", "input/key", "sources/current", "audio/volume"].contains(path),
              let url = URL(string: "http://\(device.host):1925/1/\(path)") else {
            throw TVControlError.invalidResponse
        }
        var request = URLRequest(url: url)
        request.httpMethod = body == nil ? "GET" : "POST"
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        do {
            let (data, response) = try await activeSession().data(for: request, atMost: 64_000)
            try check(epoch)
            guard let http = response as? HTTPURLResponse, http.url == url,
                  data.count <= 64_000 else { throw TVControlError.invalidResponse }
            guard http.statusCode == 200 else {
                if http.statusCode == 401 || http.statusCode == 403 {
                    throw TVControlError.permissionDenied("Philips TV requires authorization not supported by Orbit's experimental v1 remote.")
                }
                throw TVControlError.rejected(status: http.statusCode, message: "Philips TV rejected the request.")
            }
            return data
        } catch let error as TVControlError { throw error }
        catch {
            try check(epoch)
            if error is CancellationError || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            throw TVControlError.unreachable
        }
    }
}

import Foundation

// Beta. Older Panasonic Viera TVs, about 2012 to 2017, that take a phone
// remote without encryption. Newer ones need a value that was extracted from
// Panasonic's own app, which Orbit won't include, so it says so instead.
// Protocol references: florianholzapfel/panasonic-viera (MIT) and
// AntonioMeireles/homebridge-vieramatic (Apache-2.0); independently implemented.

/// What a Panasonic TV says about itself.
struct PanasonicTV: Equatable, Sendable {
    static let port = 55_000

    let id: String
    let name: String
    let host: String

    init?(host: String, reply: VestelHTTP.Reply) {
        guard reply.status == 200, let fields = TVDescriptionParser.fields(in: reply.body),
              fields["manufacturer"]?.lowercased().contains("panasonic") == true,
              let udn = fields["udn"]?.lowercased(), udn.hasPrefix("uuid:"),
              let uuid = UUID(uuidString: String(udn.dropFirst(5))) else { return nil }
        self.host = host
        id = "panasonic-" + uuid.uuidString.lowercased()
        let label = [fields["friendlyname"], fields["modelnumber"].map { "Panasonic \($0)" }]
            .compactMap { $0 }.first { !$0.isEmpty } ?? "Panasonic TV"
        name = String(label.prefix(80))
    }

    func device(_ actions: PanasonicActions) -> TVDevice {
        TVDevice(id: id, name: name, platform: .panasonic, host: host, port: Self.port,
                 capabilities: actions.capabilities)
    }
}

/// The list of things a TV's firmware says it can do.
struct PanasonicActions: Equatable, Sendable {
    let takesKeys: Bool
    let needsEncryption: Bool
    let opensApps: Bool

    init?(_ reply: VestelHTTP.Reply) {
        guard reply.status == 200 else { return nil }
        let text = String(decoding: reply.body, as: UTF8.self)
        func offers(_ action: String) -> Bool { text.contains("<name>\(action)</name>") }
        takesKeys = offers("X_SendKey")
        needsEncryption = offers("X_GetEncryptSessionId")
        opensApps = offers("X_GetAppList") && offers("X_LaunchApp")
    }

    var capabilities: Set<TVCapability> {
        var result: Set<TVCapability> = [
            .directionalNavigation, .touchpad, .power, .volume, .mute, .playback, .channels, .inputSelection
        ]
        if opensApps { result.insert(.appLaunching) }
        return result
    }
}

enum PanasonicWire {
    static let source = "NRC_CHG_INPUT-ONOFF"

    static func key(_ command: RemoteCommand) -> String {
        let name = switch command {
        case .power: "POWER"
        case .up: "UP"
        case .down: "DOWN"
        case .left: "LEFT"
        case .right: "RIGHT"
        case .select: "ENTER"
        case .back: "RETURN"
        case .home: "HOME"
        case .volumeUp: "VOLUP"
        case .volumeDown: "VOLDOWN"
        case .mute: "MUTE"
        case .play: "PLAY"
        case .pause: "PAUSE"
        case .rewind: "REW"
        case .fastForward: "FF"
        case .channelUp: "CH_UP"
        case .channelDown: "CH_DOWN"
        case .menu: "MENU"
        case .guide: "EPG"
        case .info: "INFO"
        case .digit0: "D0"
        case .digit1: "D1"
        case .digit2: "D2"
        case .digit3: "D3"
        case .digit4: "D4"
        case .digit5: "D5"
        case .digit6: "D6"
        case .digit7: "D7"
        case .digit8: "D8"
        case .digit9: "D9"
        }
        return "NRC_\(name)-ONOFF"
    }

    static func request(_ action: String, _ body: String = "", host: String) throws -> URLRequest {
        guard let url = URL(string: "http://\(host):\(PanasonicTV.port)/nrc/control_0") else {
            throw TVControlError.invalidResponse
        }
        let service = "urn:panasonic-com:service:p00NetworkControl:1"
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("text/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue("\"\(service)#\(action)\"", forHTTPHeaderField: "SOAPAction")
        request.httpBody = Data((
            "<?xml version=\"1.0\" encoding=\"utf-8\"?>" +
            "<s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\" " +
            "s:encodingStyle=\"http://schemas.xmlsoap.org/soap/encoding/\"><s:Body>" +
            "<u:\(action) xmlns:u=\"\(service)\">\(body)</u:\(action)></s:Body></s:Envelope>"
        ).utf8)
        return request
    }

    /// Finds `product_id=…'Name'` in the TV's own list format.
    static func apps(_ data: Data) -> [TVApp] {
        var text = String(decoding: data, as: UTF8.self)
        // Names can be escaped twice, and "&" has to come first.
        for _ in 0..<2 {
            for (code, sign) in [("&amp;", "&"), ("&apos;", "'"), ("&quot;", "\""), ("&lt;", "<"), ("&gt;", ">")] {
                text = text.replacingOccurrences(of: code, with: sign)
            }
        }
        var seen: Set<String> = []
        return text.matches(of: #/(product_id|resource_id)=([0-9A-Za-z]{1,32})'([^']{1,80})'/#).compactMap { match in
            let id = "\(match.output.1)=\(match.output.2)"
            guard seen.count < 200, seen.insert(id).inserted else { return nil }
            return TVApp(id: id, name: String(match.output.3))
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    static func isAppID(_ id: String) -> Bool {
        id.wholeMatch(of: #/(product_id|resource_id)=[0-9A-Za-z]{1,32}/#) != nil
    }
}

enum PanasonicReader {
    static func isWorthReading(_ response: SSDPResponse) -> Bool {
        guard response.platformHint == nil, let host = response.location.host,
              TVEndpointAddress.isPrivateIPv4(host) else { return false }
        let clues = [response.usn, response.searchTarget, response.server].compactMap { $0 }
        return response.location.port == PanasonicTV.port ||
            clues.joined(separator: " ").lowercased().contains("panasonic")
    }

    /// Reads the TV without pressing anything.
    static func read(host: String, http: VestelHTTP = VestelHTTP()) async throws -> (tv: PanasonicTV, actions: PanasonicActions)? {
        guard TVEndpointAddress.isPrivateIPv4(host),
              let about = URL(string: "http://\(host):\(PanasonicTV.port)/nrc/ddd.xml"),
              let list = URL(string: "http://\(host):\(PanasonicTV.port)/nrc/sdd_0.xml") else { return nil }
        guard let tv = PanasonicTV(host: host, reply: try await http.send(URLRequest(url: about), timeout: 3)),
              let actions = PanasonicActions(try await http.send(URLRequest(url: list), timeout: 3)) else { return nil }
        return (tv, actions)
    }

    /// Only a TV that Orbit can control.
    static func find(host: String, http: VestelHTTP = VestelHTTP()) async -> TVDevice? {
        guard let found = try? await read(host: host, http: http),
              found.actions.takesKeys, !found.actions.needsEncryption else { return nil }
        return found.tv.device(found.actions)
    }
}

@MainActor
final class PanasonicVieraAdapter: TVControlling {
    static let encryptedHelp =
        "This Panasonic TV only accepts Panasonic’s own app. Orbit works with older models, from about 2012 to 2017."
    static let remoteOffHelp =
        "Your TV isn’t accepting a phone remote. In the TV’s menu, open Network, then TV Remote App Settings, and turn it on. Then try again."

    private(set) var device: TVDevice
    var onStage: ((TVConnectionStage) -> Void)?
    private let expectedIdentity: String?
    private let http: VestelHTTP
    private var generation = 0
    private var isConnected = false
    private var knownApps: [TVApp]?

    init(device: TVDevice, expectedIdentity: String? = nil, http: VestelHTTP = VestelHTTP()) {
        self.device = device
        self.expectedIdentity = expectedIdentity
        self.http = http
    }

    func identify() async throws -> TVDevice {
        let found: (tv: PanasonicTV, actions: PanasonicActions)
        do {
            guard let reply = try await PanasonicReader.read(host: device.host, http: http) else {
                throw TVControlError.invalidResponse
            }
            found = reply
        } catch {
            throw try Self.controlError(error)
        }
        onStage?(.network)
        for expected in [expectedIdentity, TVReconnectIdentity.expectedID(for: device)] {
            if let expected, expected != found.tv.id { throw TVControlError.otherDevice }
        }
        onStage?(.identity)
        guard !found.actions.needsEncryption else { throw TVControlError.permissionDenied(Self.encryptedHelp) }
        guard found.actions.takesKeys else { throw TVControlError.permissionDenied(Self.remoteOffHelp) }
        return found.tv.device(found.actions)
    }

    func connect() async throws -> TVConnectionInfo {
        let epoch = generation
        isConnected = false
        let identified = try await identify()
        try check(epoch)
        device = identified
        isConnected = true
        knownApps = nil
        return TVConnectionInfo(capabilities: device.capabilities)
    }

    func disconnect() async {
        generation += 1
        isConnected = false
        knownApps = nil
    }

    func send(_ command: RemoteCommand) async throws { try await press(PanasonicWire.key(command)) }

    private func press(_ key: String) async throws {
        _ = try await perform("X_SendKey", "<X_KeyEvent>\(key)</X_KeyEvent>", problem: "Your TV didn’t accept that button.")
    }

    var delivery: TVDelivery { .acknowledged }

    /// Says nothing about power: some of these TVs keep answering on standby.
    func readState() async -> TVLiveState? {
        let epoch = generation
        guard (try? await confirmIdentity(epoch)) != nil else { return nil }
        var reader = TVSoundReader.panasonic
        reader.http = http
        let sound = await reader.read(host: device.host)
        guard generation == epoch, sound.volume != nil || sound.muted != nil else { return nil }
        var state = TVLiveState()
        (state.volume, state.muted) = sound
        return state
    }

    func send(text: String) async throws { throw TVControlError.unsupported }

    func apps() async throws -> [TVApp] {
        guard device.capabilities.contains(.appLaunching) else { return [] }
        if let knownApps { return knownApps }
        let found = PanasonicWire.apps(try await perform("X_GetAppList", problem: "Your TV didn’t share its apps."))
        // An empty answer isn't kept, so Try Again really asks again.
        if !found.isEmpty { knownApps = found }
        return found
    }

    func launch(app: TVApp) async throws {
        guard device.capabilities.contains(.appLaunching), PanasonicWire.isAppID(app.id) else {
            throw TVControlError.unsupported
        }
        _ = try await perform(
            "X_LaunchApp",
            "<X_AppType>vc_app</X_AppType><X_LaunchKeyword>\(app.id)</X_LaunchKeyword>",
            problem: "Your TV didn’t open \(app.name)."
        )
    }

    /// Steps through the inputs, like the button on Panasonic's own remote.
    func inputs() async throws -> [TVInput] { [TVInput(id: "source", name: "Source")] }

    func select(input: TVInput) async throws {
        guard input.id == "source" else { throw TVControlError.unsupported }
        try await press(PanasonicWire.source)
    }

    private func perform(_ action: String, _ body: String = "", problem: String) async throws -> Data {
        let epoch = generation
        try await confirmIdentity(epoch)
        let reply: VestelHTTP.Reply
        do {
            // Never sent twice: after a timeout the TV may have taken it.
            reply = try await http.send(PanasonicWire.request(action, body, host: device.host), timeout: 4)
        } catch {
            throw try Self.controlError(error)
        }
        try check(epoch)
        switch reply.status {
        case 200..<300: return reply.body
        case 401, 403: throw TVControlError.permissionDenied(Self.remoteOffHelp)
        default: throw TVControlError.rejected(status: reply.status, message: problem)
        }
    }

    /// Asks the TV who it is, right before each request. Nothing stays
    /// connected, and iOS doesn't promise that two requests share a connection,
    /// so a TV that takes over the address in between can't be noticed.
    private func confirmIdentity(_ epoch: Int) async throws {
        guard isConnected, let url = URL(string: "http://\(device.host):\(PanasonicTV.port)/nrc/ddd.xml") else {
            throw TVControlError.unreachable
        }
        let reply: VestelHTTP.Reply
        do {
            reply = try await http.send(URLRequest(url: url), timeout: 3)
        } catch {
            throw try Self.controlError(error)
        }
        try check(epoch)
        // An unreadable answer stops this request, but isn't another TV.
        guard let tv = PanasonicTV(host: device.host, reply: reply) else { throw TVControlError.invalidResponse }
        guard tv.id == device.id else {
            isConnected = false
            throw TVControlError.otherDevice
        }
    }

    private func check(_ epoch: Int) throws {
        try Task.checkCancellation()
        guard epoch == generation else { throw CancellationError() }
    }

    private static func controlError(_ error: Error) throws -> TVControlError {
        try Task.checkCancellation()
        if error is CancellationError || (error as? URLError)?.code == .cancelled { throw CancellationError() }
        return error as? TVControlError ?? .unreachable
    }
}

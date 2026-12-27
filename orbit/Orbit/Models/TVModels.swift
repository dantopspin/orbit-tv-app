import Foundation

enum TVPlatform: String, Codable, CaseIterable, Hashable, Sendable {
    case roku
    case samsung
    case lgWebOS
    case androidTV
    case fireTV
    case vidaa
    case vizio
    case philips
    case vestel
    case panasonic
    case unknown

    var displayName: String {
        switch self {
        case .roku: return "Roku"
        case .samsung: return "Samsung"
        case .lgWebOS: return "LG webOS"
        case .androidTV: return "Google / Android TV"
        case .fireTV: return "Fire TV"
        case .vidaa: return "VIDAA"
        case .vizio: return "Vizio"
        case .philips: return "Philips"
        case .vestel: return "Vestel"
        case .panasonic: return "Panasonic"
        case .unknown: return "Smart TV"
        }
    }

    /// Support is new, so Orbit says so before connecting.
    var isBeta: Bool {
        switch self {
        case .vizio, .philips, .vestel, .panasonic: true
        default: false
        }
    }

    /// The short name for lists of saved TVs.
    var brandName: String {
        switch self {
        case .lgWebOS: return "LG"
        case .androidTV: return "Google TV"
        default: return displayName
        }
    }
}

enum TVCapability: String, Codable, Hashable, Sendable {
    case directionalNavigation
    case touchpad
    case keyboard
    case power
    case volume
    case mute
    case inputSelection
    case appLaunching
    case playback
    case channels
    case wakeOnLAN
    case nativePressRelease
    case appShortcuts
}

extension TVPlatform {
    /// Whether Orbit knows this platform's Menu, Guide, Info and number keys.
    /// Not a capability: a new one isn't saved with the TV, so the More key
    /// would appear later than the keys next to it and move them.
    var hasMoreButtons: Bool {
        switch self {
        case .samsung, .lgWebOS, .androidTV, .panasonic: true
        default: false
        }
    }
}

/// The TV that last reached a successful connection, persisted on the
/// device so the next launch can probe its address before (and alongside)
/// the network scan.
struct LastReachedTVRecord: Codable, Equatable, Sendable {
    let platformRawValue: String
    let host: String
    let name: String
    let port: Int?
    // Optional so records saved before this field existed still decode.
    let lastConnectedAt: Date?
}

struct TVDevice: Identifiable, Codable, Hashable, Sendable {
    var id: String
    var name: String
    var platform: TVPlatform
    var host: String
    var port: Int?
    var roomName: String?
    var discoveryID: String?
    var discoveryIDs: Set<String>?
    var capabilities: Set<TVCapability>
    // Optional for backwards compatibility with existing saved devices.
    var macAddresses: [String]?
    var manualWakeMAC: String?

    var wakeAddresses: [String] {
        // A Vestel TV is known by its hardware address, so that is in its ID.
        let identity = platform == .vestel ? [String(id.dropFirst("vestel-".count))] : []
        return TVMACAddress.normalized((macAddresses ?? []) + [manualWakeMAC].compactMap { $0 } + identity) ?? []
    }

    init(
        id: String,
        name: String,
        platform: TVPlatform,
        host: String,
        port: Int? = nil,
        roomName: String? = nil,
        discoveryID: String? = nil,
        discoveryIDs: Set<String>? = nil,
        capabilities: Set<TVCapability> = [],
        macAddresses: [String]? = nil,
        manualWakeMAC: String? = nil
    ) {
        self.id = id
        self.name = name
        self.platform = platform
        self.host = host
        self.port = port
        self.roomName = roomName
        self.discoveryID = discoveryID
        self.discoveryIDs = discoveryIDs
        self.capabilities = capabilities
        self.macAddresses = TVMACAddress.normalized(macAddresses ?? [])
        self.manualWakeMAC = manualWakeMAC.flatMap { TVMACAddress.normalized([$0])?.first }
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, platform, host, port, roomName, discoveryID, discoveryIDs
        case capabilities, macAddresses, manualWakeMAC
    }

    // A capability introduced by a newer build must not make the entire
    // saved-TV array unreadable. Unknown names are not treated as supported.
    // Identity, platform and other required fields remain strictly decoded.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        platform = try container.decode(TVPlatform.self, forKey: .platform)
        host = try container.decode(String.self, forKey: .host)
        port = try container.decodeIfPresent(Int.self, forKey: .port)
        roomName = try container.decodeIfPresent(String.self, forKey: .roomName)
        discoveryID = try container.decodeIfPresent(String.self, forKey: .discoveryID)
        discoveryIDs = try container.decodeIfPresent(Set<String>.self, forKey: .discoveryIDs)
        let names = try container.decode([String].self, forKey: .capabilities)
        capabilities = Set(names.compactMap(TVCapability.init(rawValue:)))
        macAddresses = try container.decodeIfPresent([String].self, forKey: .macAddresses)
        manualWakeMAC = try container.decodeIfPresent(String.self, forKey: .manualWakeMAC)
    }

    var discoveryAliases: Set<String> {
        var aliases = discoveryIDs ?? []

        if let discoveryID,
           !discoveryID.isEmpty {
            aliases.insert(discoveryID)
        }

        return aliases
    }

    mutating func formDiscoveryAliases(
        _ aliases: Set<String>
    ) {
        var merged = discoveryAliases
        merged.formUnion(
            aliases.filter { !$0.isEmpty }
        )

        discoveryIDs =
            merged.isEmpty ? nil : merged

        // New writes use the alias set. Keep the legacy field only for
        // decoding existing installs.
        discoveryID = nil
    }
}

/// The previous native repository baseline decodes capabilities as a closed enum.
/// New session-only flags must not enter the persisted capability array,
/// otherwise a hotfix based on that baseline cannot decode any saved TV.
/// Keep live capabilities intact in memory, and re-negotiate them on connect.
enum SavedTVPersistence {
    private static let baselineCapabilities: Set<TVCapability> = [
        .directionalNavigation, .touchpad, .keyboard, .power, .volume,
        .mute, .inputSelection, .appLaunching, .playback, .channels, .wakeOnLAN
    ]

    static func encode(_ devices: [TVDevice]) throws -> Data {
        let compatible = devices.map { device in
            var persisted = device
            persisted.capabilities.formIntersection(baselineCapabilities)
            return persisted
        }
        return try JSONEncoder().encode(compatible)
    }
}

enum RemoteCommand: String, CaseIterable, Hashable, Sendable {
    case power
    case up
    case down
    case left
    case right
    case select
    case back
    case home
    case volumeUp
    case volumeDown
    case mute
    case rewind
    case play
    case pause
    case fastForward
    case channelUp
    case channelDown
    case menu
    case guide
    case info
    case digit0, digit1, digit2, digit3, digit4
    case digit5, digit6, digit7, digit8, digit9

    /// The number keys in the order of a keypad: 1 to 9, then 0.
    static let digits: [RemoteCommand] = [
        .digit1, .digit2, .digit3, .digit4, .digit5,
        .digit6, .digit7, .digit8, .digit9, .digit0
    ]

    /// 0 to 9 for a number key.
    var digit: Int? {
        rawValue.hasPrefix("digit") ? Int(rawValue.dropFirst(5)) : nil
    }

    var coalescesWhilePending: Bool {
        switch self {
        case .up, .down, .left, .right,
             .volumeUp, .volumeDown,
             .channelUp, .channelDown:
            return true
        default:
            return false
        }
    }
}

struct TVApp: Identifiable, Hashable, Sendable {
    var id: String
    var name: String
}

struct TVInput: Identifiable, Hashable, Sendable {
    var id: String
    var name: String
}

struct TVLiveState: Equatable, Sendable {
    var volume: Int?
    var muted: Bool?
    var foregroundAppID: String?
    var soundOutput: String?
    var powerState: TVConnectionState?
    var apps: [TVApp]?
    var inputs: [TVInput]?
    var inputID: String?
    var playback: TVPlayback?
}

enum TVAdapterEvent: Equatable, Sendable {
    case macAddressesChanged([String])
    case liveStateChanged(TVLiveState)
    case disconnected(message: String?)
    case powerStateChanged(TVConnectionState)
    case pairingRevoked(message: String?)
}

enum TVConnectionState: Equatable, Sendable {
    case connecting
    case connected
    case off
    case unavailable

    var label: String {
        switch self {
        case .connecting: return "Connecting…"
        case .connected: return "Connected"
        case .off: return "TV is off"
        case .unavailable: return "Not connected"
        }
    }
}


enum TVPairingRequirement: Equatable, Sendable {
    case none
    case confirmation(message: String?)
    case pin(length: Int?, message: String?)
}

enum TVPairingResponse: Equatable, Sendable {
    case confirmed
    case pin(String)
}

struct TVConnectionInfo: Equatable, Sendable {
    var state: TVConnectionState
    var capabilities: Set<TVCapability>
    var pairingRequirement: TVPairingRequirement

    init(
        state: TVConnectionState = .connected,
        capabilities: Set<TVCapability>,
        pairingRequirement: TVPairingRequirement = .none
    ) {
        self.state = state
        self.capabilities = capabilities
        self.pairingRequirement = pairingRequirement
    }
}

enum RemoteControlMode: String, Codable, CaseIterable, Hashable, Sendable {
    case dpad
    case touchpad

    var title: String {
        switch self {
        case .dpad: return "Buttons"
        case .touchpad: return "Swipe"
        }
    }
}

struct RemoteCustomizationPreferences: Codable, Equatable, Sendable {
    var defaultMode: RemoteControlMode = .dpad
    var showInput = true
    var showPlayback = true
    var showKeyboard = true
    var showApps = true
}

enum RemoteFavoriteKind: String, Codable, Hashable, Sendable {
    case app
    case input
}

extension TVDevice {
    /// The room comes first: two TVs can have the same model name.
    var shortcutName: String { roomName.map { "\($0) · \(name)" } ?? name }
}

struct RemoteFavorite: Identifiable, Codable, Hashable, Sendable {
    var id: String { "\(kind.rawValue)|\(targetID)" }

    let kind: RemoteFavoriteKind
    let targetID: String
    let name: String
}


// Protocol PINs are ASCII on the wire, not arbitrary Unicode digits.
enum TVPairingCode {
    static func normalized(_ value: String, length: Int, decimalOnly: Bool = false) -> String {
        let bytes: [UInt8] = value.utf8.compactMap { byte in
            if (48...57).contains(byte) { return byte }
            guard !decimalOnly else { return nil }
            if (65...70).contains(byte) { return byte }
            if (97...102).contains(byte) { return byte - 32 }
            return nil
        }
        return String(decoding: bytes.prefix(max(0, length)), as: UTF8.self)
    }
}


// Reconnect only accepts the same canonical protocol identity, never an
// address, Bonjour friendly name or discovery alias.
enum TVReconnectIdentity {
    static func expectedID(for device: TVDevice) -> String? {
        let prefix: String
        switch device.platform {
        case .samsung: prefix = "samsung-"
        case .lgWebOS: prefix = "lg-"
        case .androidTV: prefix = "androidtv-"
        case .vizio: prefix = "vizio-"
        case .philips: prefix = "philips-"
        case .vestel: prefix = "vestel-"
        case .panasonic: prefix = "panasonic-"
        default: return nil
        }
        guard device.id.hasPrefix(prefix) else { return nil }
        let suffix = String(device.id.dropFirst(prefix.count))
        guard !suffix.isEmpty, suffix.lowercased() != device.host.lowercased() else { return nil }
        let hexLengths: [TVPlatform: Int] = [.androidTV: 32, .vizio: 64, .philips: 64, .vestel: 12]
        if let length = hexLengths[device.platform] {
            guard suffix.count == length,
                  suffix.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
        } else {
            // Old manual candidates may still contain a previous IP.
            if suffix.contains(":") && !suffix.hasPrefix("uuid:") { return nil }
            if suffix.split(separator: ".").count == 4,
               suffix.split(separator: ".").allSatisfy({ UInt8($0) != nil }) { return nil }
        }
        return device.id
    }

    static func matches(expectedID: String, platform: TVPlatform, candidate: TVDevice) -> Bool {
        candidate.platform == platform && candidate.id == expectedID &&
            self.expectedID(for: candidate) == expectedID
    }
}


enum TVEndpointAddress {
    static func isPrivateIPv4(_ host: String) -> Bool {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4,
              parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }),
              let a = UInt8(parts[0]), let b = UInt8(parts[1]),
              UInt8(parts[2]) != nil, let d = UInt8(parts[3]), d != 0, d != 255,
              parts.allSatisfy({ String(UInt8($0) ?? 0) == String($0) })
        else { return false }
        return a == 10 || (a == 172 && (16...31).contains(b)) || (a == 192 && b == 168)
    }


    /// RFC 3986 URL authority syntax; keep stored hosts unchanged.
    /// Scoped literals are intentionally not advertised as supported.
    static func urlHost(_ host: String) -> String {
        if host.hasPrefix("["), host.hasSuffix("]") { return host }
        return host.contains(":") ? "[\(host)]" : host
    }
}


// Only six-byte unicast addresses may be used as wake targets.
enum TVMACAddress {
    static func bytes(_ raw: String) -> [UInt8]? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let hex = trimmed.replacingOccurrences(of: ":", with: "")
            .replacingOccurrences(of: "-", with: "")
        guard hex.utf8.count == 12,
              hex.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }) else { return nil }
        let characters = Array(hex)
        var result: [UInt8] = []
        for offset in stride(from: 0, to: 12, by: 2) {
            guard let byte = UInt8(String(characters[offset..<offset + 2]), radix: 16) else { return nil }
            result.append(byte)
        }
        guard result[0] & 1 == 0, result.contains(where: { $0 != 0 }) else { return nil }
        return result
    }

    static func normalized(_ raw: [String]) -> [String]? {
        let values = Set(raw.compactMap { value in
            bytes(value)?.map { String(format: "%02x", $0) }.joined(separator: ":")
        }).sorted()
        return values.isEmpty ? nil : Array(values.prefix(4))
    }

    static func lgConnectionAddresses(_ payload: [String: Any]) -> [String]? {
        // Only the TV's own explicitly named interfaces, never arbitrary
        // nested gateway/router/peer MAC addresses.
        let addresses = ["wiredInfo", "wifiInfo"].compactMap {
            (payload[$0] as? [String: Any])?["macAddress"] as? String
        }
        return normalized(addresses)
    }
}

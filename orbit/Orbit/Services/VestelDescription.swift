import Foundation

// Vestel makes TVs sold as Daewoo, JVC, Toshiba, Hitachi, Telefunken and
// others. Each one publishes a small description of itself on the home
// network. This file only reads it. Buttons are in VestelTVAdapter.swift,
// which isn't part of the App Store version.

/// Every request to a Vestel TV has to pass here first.
enum VestelSafety {
    /// Some sets run any text sent to port 1986 as a system command.
    static let forbiddenPorts: Set<Int> = [1986]

    static func allows(_ url: URL, method: String) -> Bool {
        guard url.scheme?.lowercased() == "http", url.user == nil, url.password == nil,
              let host = url.host, TVEndpointAddress.isPrivateIPv4(host) else { return false }
        let port = url.port ?? 80
        guard (1...65_535).contains(port), !forbiddenPorts.contains(port) else { return false }

        // Merely reading the older button address restarted one TV.
        let folders = url.path.lowercased().split(separator: "/")
        if folders.starts(with: ["apps", "vr"]) { return method == "POST" }
        return true
    }
}

struct VestelHTTP: Sendable {
    struct Reply: Sendable {
        let status: Int
        let body: Data
        let applicationURL: String?
    }

    static let largestReply = 64_000

    var configuration: @Sendable () -> URLSessionConfiguration = { .ephemeral }

    /// Opens a new connection each time: these TVs stall on a reused one.
    func send(_ request: URLRequest, timeout: TimeInterval) async throws -> Reply {
        guard let url = request.url, VestelSafety.allows(url, method: request.httpMethod ?? "GET") else {
            throw URLError(.unsupportedURL)
        }
        let configuration = configuration()
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.waitsForConnectivity = false
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.connectionProxyDictionary = [:]
        let session = URLSession(configuration: configuration, delegate: VestelNoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        var body = Data()
        for try await byte in bytes {
            body.append(byte)
            guard body.count <= Self.largestReply else { throw URLError(.dataLengthExceedsMaximum) }
        }
        return Reply(status: http.statusCode, body: body,
                     applicationURL: http.value(forHTTPHeaderField: "Application-URL"))
    }
}

private final class VestelNoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// What a Vestel TV says about itself.
struct VestelTV: Equatable, Sendable {
    let host: String
    /// Where the description was read.
    let port: Int
    let name: String
    /// The TV's own hardware addresses, the steadiest first.
    let hardwareAddresses: [String]
    /// Where the TV says its services are, when it says so.
    let servicesURL: URL?
    /// An ID that only lasts until the TV restarts.
    let passingID: String?

    /// What has to stay the same while Orbit controls this TV. Never its
    /// address or name, which another TV can have as well.
    var proof: String? { identities.first ?? passingID }

    /// The hardware address, because the ID in the description can change
    /// whenever the TV restarts. A TV that doesn't share one is known only by
    /// its place on the network, which Orbit never treats as proof.
    var id: String { identities.first ?? "vestel-\(host)" }

    private var identities: [String] {
        hardwareAddresses.map { "vestel-" + $0.replacingOccurrences(of: ":", with: "") }
    }

    var device: TVDevice {
        // The hardware address is already in the ID, where
        // `TVDevice.wakeAddresses` finds it.
        var capabilities: Set<TVCapability> = [
            .directionalNavigation, .touchpad, .volume, .mute, .channels, .playback, .inputSelection
        ]
        // Apps open at the address the TV gives for its services.
        if servicesURL != nil { capabilities.insert(.appLaunching) }
        return TVDevice(id: id, name: name, platform: .vestel, host: host, port: port,
                        discoveryIDs: identities.count > 1 ? Set(identities.dropFirst()) : nil,
                        capabilities: capabilities)
    }

    init?(host: String, port: Int, reply: VestelHTTP.Reply) {
        guard reply.status == 200, let fields = TVDescriptionParser.fields(in: reply.body),
              Self.isVestel(fields) else { return nil }

        let (label, labelAddress) = Self.splitName(fields["friendlyname"] ?? "")
        var addresses: [String] = []
        // Cable and Wi-Fi have their own address. "mac" stays the same whichever is in use.
        for raw in [fields["mac"], fields["wifi_mac"], fields["eth_mac"], labelAddress] {
            guard let raw, let address = TVMACAddress.normalized([raw])?.first,
                  !addresses.contains(address) else { continue }
            addresses.append(address)
        }

        self.host = host
        self.port = port
        hardwareAddresses = addresses
        servicesURL = Self.servicesURL(reply.applicationURL, host: host)
        passingID = fields["udn"]

        let brand = [label, fields["name"] ?? "", fields["manufacturer"] ?? ""].first { !$0.isEmpty } ?? "Smart"
        name = brand.lowercased().contains("tv") ? String(brand.prefix(80)) : String(brand.prefix(77)) + " TV"
    }

    /// A reply alone proves nothing: Chromecasts and other TVs answer the same
    /// question. Only Vestel's name or Vestel's own extra fields count.
    private static func isVestel(_ fields: [String: String]) -> Bool {
        let makers = ["manufacturer", "modelname", "name", "tv_version"]
        // Hisense TVs publish a similar page at the same address.
        if (makers + ["friendlyname"]).contains(where: { fields[$0]?.lowercased().contains("hisense") == true }) { return false }
        if makers.contains(where: { fields[$0]?.lowercased().contains("vestel") == true }) { return true }
        return fields["tv_version"] != nil && (fields["software_version"] != nil || fields["mac"] != nil)
    }

    /// "DAEWOO_48:6d:bb:01:02:03" is a brand and a hardware address.
    private static func splitName(_ name: String) -> (String, String?) {
        guard let separator = name.lastIndex(of: "_") else { return (name, nil) }
        let suffix = String(name[name.index(after: separator)...])
        guard TVMACAddress.normalized([suffix]) != nil else { return (name, nil) }
        return (String(name[..<separator]), suffix)
    }

    /// The TV may only point at itself.
    private static func servicesURL(_ value: String?, host: String) -> URL? {
        guard let value, let url = URL(string: value.trimmingCharacters(in: .whitespaces)),
              url.host == host, url.port != nil, url.query == nil, url.fragment == nil,
              VestelSafety.allows(url, method: "GET") else { return nil }
        return url
    }
}

/// Reads every simple field of a TV's description, wherever the TV put it.
final class TVDescriptionParser: NSObject, XMLParserDelegate {
    private var fields: [String: String] = [:]
    private var text = ""

    static func fields(in data: Data) -> [String: String]? {
        // A real description never defines its own document types.
        guard data.count <= VestelHTTP.largestReply,
              data.range(of: Data("<!DOCTYPE".utf8)) == nil,
              data.range(of: Data("<!ENTITY".utf8)) == nil else { return nil }
        let reader = TVDescriptionParser()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = reader
        return parser.parse() ? reader.fields : nil
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String]) {
        text = ""
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        text = ""
        let name = elementName.lowercased()
        if !value.isEmpty, fields[name] == nil { fields[name] = value }
    }
}

enum VestelTVReader {
    /// Where known sets publish their description, newest first. Used only
    /// when the TV hasn't said where it is.
    static let descriptionPorts = [56_790, 56_792, 56_789]

    /// Whether a search reply is worth a closer look. Reading every device on
    /// the network would be slow and pointless.
    static func isWorthReading(_ response: SSDPResponse) -> Bool {
        guard response.platformHint == nil, let host = response.location.host,
              TVEndpointAddress.isPrivateIPv4(host) else { return false }
        let clues = [response.usn, response.searchTarget, response.server].compactMap { $0 }
        let text = clues.joined(separator: " ").lowercased()
        return text.contains("dial-multiscreen") || text.contains("quick_ssdp") ||
            text.contains("vestel") || response.location.lastPathComponent == "dd.xml"
    }

    static func read(_ response: SSDPResponse, http: VestelHTTP = VestelHTTP()) async -> VestelTV? {
        guard isWorthReading(response), let host = response.location.host else { return nil }
        if response.location.pathExtension.lowercased() == "xml",
           let tv = await read(response.location, http: http) { return tv }
        // Some older sets point at another app's page instead.
        return await read(host: host, http: http)
    }

    static func read(
        host: String, knownPort: Int? = nil, http: VestelHTTP = VestelHTTP(),
        isReachable: @escaping @Sendable (String, UInt16) async -> Bool = {
            await LocalTCPProbe.isReachable(host: $0, port: $1, timeout: 1)
        }
    ) async -> VestelTV? {
        guard TVEndpointAddress.isPrivateIPv4(host) else { return nil }
        var ports = descriptionPorts
        if let knownPort, !VestelSafety.forbiddenPorts.contains(knownPort) {
            ports.removeAll { $0 == knownPort }
            ports.insert(knownPort, at: 0)
        }

        let open = await withTaskGroup(of: Int?.self) { group in
            for port in ports {
                guard let number = UInt16(exactly: port) else { continue }
                group.addTask { await isReachable(host, number) ? port : nil }
            }
            var open: Set<Int> = []
            for await port in group { if let port { open.insert(port) } }
            return open
        }

        // One at a time: these TVs handle a single request.
        for port in ports where open.contains(port) {
            guard !Task.isCancelled, let url = URL(string: "http://\(host):\(port)/dd.xml") else { return nil }
            if let tv = await read(url, http: http) { return tv }
        }
        return nil
    }

    private static func read(_ url: URL, http: VestelHTTP) async -> VestelTV? {
        guard let host = url.host else { return nil }
        var request = URLRequest(url: url)
        request.setValue("application/xml", forHTTPHeaderField: "Accept")
        guard let reply = try? await http.send(request, timeout: 2.5) else { return nil }
        return VestelTV(host: host, port: url.port ?? 80, reply: reply)
    }
}

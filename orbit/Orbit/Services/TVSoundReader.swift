import Foundation

/// Reads volume and mute through UPnP RenderingControl, a public standard that
/// Samsung and Panasonic TVs answer on the home network. It changes nothing.
/// Addresses checked against Stoeckie/smartthings-samsung-tv-local and
/// AntonioMeireles/homebridge-vieramatic (both Apache-2.0).
struct TVSoundReader: Sendable {
    let port: Int
    let path: String
    var http = VestelHTTP()

    static let samsung = Self(port: 9_197, path: "/upnp/control/RenderingControl1")
    static let panasonic = Self(port: PanasonicTV.port, path: "/dmr/control_0")

    func read(host: String) async -> (volume: Int?, muted: Bool?) {
        async let volume = value("Volume", host: host)
        async let muted = value("Mute", host: host)
        return (Self.volume(await volume), Self.muted(await muted))
    }

    static func volume(_ text: String?) -> Int? {
        text.flatMap { Int($0) }.flatMap { (0...100).contains($0) ? $0 : nil }
    }

    static func muted(_ text: String?) -> Bool? {
        switch text?.lowercased() {
        case "1", "true": true
        case "0", "false": false
        default: nil
        }
    }

    private func value(_ name: String, host: String) async -> String? {
        guard TVEndpointAddress.isPrivateIPv4(host),
              let url = URL(string: "http://\(host):\(port)\(path)") else { return nil }
        let service = "urn:schemas-upnp-org:service:RenderingControl:1"
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("text/xml; charset=\"utf-8\"", forHTTPHeaderField: "Content-Type")
        request.setValue("\"\(service)#Get\(name)\"", forHTTPHeaderField: "SOAPAction")
        request.httpBody = Data((
            "<?xml version=\"1.0\" encoding=\"utf-8\"?>" +
            "<s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\" " +
            "s:encodingStyle=\"http://schemas.xmlsoap.org/soap/encoding/\"><s:Body>" +
            "<u:Get\(name) xmlns:u=\"\(service)\"><InstanceID>0</InstanceID><Channel>Master</Channel></u:Get\(name)>" +
            "</s:Body></s:Envelope>"
        ).utf8)
        guard let reply = try? await http.send(request, timeout: 2), reply.status == 200 else { return nil }
        return TVDescriptionParser.fields(in: reply.body)?["current\(name.lowercased())"]
    }
}

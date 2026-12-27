#if DEBUG
import Foundation
import CoreFoundation

/// Experimental, read-only Sony REST capability probe. It must never create
/// a second saved TV, infer a common identity from an IP, or send a PSK.
/// An authenticated Android TV session must explicitly own the probe.
@MainActor
final class SonyBraviaSupplement {
    struct Identity: Equatable {
        let model: String
        let serial: String
        let macAddress: String?
    }

    private let host: String
    private let ownsAndroidSession: @MainActor () -> Bool
    private let session: URLSession
    private let ownsHTTPTransport: Bool
    private var requestID = 0
    private var busy = false
    private var closed = false

    init?(device: TVDevice, session: URLSession? = nil,
          ownsAndroidSession: @escaping @MainActor () -> Bool) {
        guard device.platform == .androidTV,
              TVReconnectIdentity.expectedID(for: device) == device.id,
              TVEndpointAddress.isPrivateIPv4(device.host) else { return nil }
        self.host = device.host
        self.ownsAndroidSession = ownsAndroidSession
        self.ownsHTTPTransport = session == nil
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 3
            configuration.timeoutIntervalForResource = 5
            configuration.waitsForConnectivity = false
            configuration.httpShouldSetCookies = false
            configuration.urlCache = nil
            configuration.connectionProxyDictionary = [:]
            self.session = URLSession(configuration: configuration,
                                      delegate: SonyNoRedirect(), delegateQueue: nil)
        }
    }

    func close() {
        closed = true
        if ownsHTTPTransport { session.invalidateAndCancel() }
    }

    func inspect() async throws -> Identity {
        let result = try await request(method: "getSystemInformation")
        guard let info = result.first as? [String: Any],
              let model = info["model"] as? String, !model.isEmpty, model.count <= 80,
              let serial = info["serial"] as? String,
              (4...80).contains(serial.utf8.count),
              serial.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 }),
              serial.contains(where: { $0 != "0" && $0 != "-" }),
              !["unknown", "default", "1234567890"].contains(serial.lowercased()) else {
            throw TVControlError.invalidResponse
        }
        let mac = (info["macAddr"] as? String).flatMap { TVMACAddress.bytes($0) == nil ? nil : $0 }
        return Identity(model: model, serial: serial, macAddress: mac)
    }

    /// Whether the TV is on. Nil when it answers something else.
    func isOn() async throws -> Bool? {
        let result = try await request(method: "getPowerStatus")
        switch (result.first as? [String: Any])?["status"] as? String {
        case "active": return true
        case "standby": return false
        default: return nil
        }
    }

    /// The speaker's volume. Many models ask for a key first, which this
    /// probe never sends.
    func sound() async throws -> (volume: Int, muted: Bool)? {
        let result = try await request(method: "getVolumeInformation", service: "audio")
        let outputs = result.first as? [[String: Any]] ?? []
        let output = outputs.first { $0["target"] as? String == "speaker" } ?? outputs.first
        guard let volume = output?["volume"] as? Int, let muted = output?["mute"] as? Bool,
              (0...100).contains(volume) else { return nil }
        return (volume, muted)
    }

    /// Dynamic IRCC table only. No fallback or privileged IRCC writes.
    func remoteCodes() async throws -> [String: String] {
        let result = try await request(method: "getRemoteControllerInfo")
        guard result.count >= 2, let codes = result[1] as? [[String: Any]],
              codes.count <= 512 else { throw TVControlError.invalidResponse }
        var mapped: [String: String] = [:]
        for code in codes {
            guard let name = code["name"] as? String, !name.isEmpty, name.count <= 80,
                  let value = code["value"] as? String, value.count <= 128,
                  let decoded = Data(base64Encoded: value), !decoded.isEmpty else { continue }
            if let existing = mapped[name], existing != value { throw TVControlError.invalidResponse }
            mapped[name] = value
        }
        return mapped
    }

    private func request(method: String, service: String = "system") async throws -> [Any] {
        guard !closed, ownsAndroidSession(), !Task.isCancelled else { throw CancellationError() }
        // Reject rather than queue work for a potentially retired session.
        guard !busy else { throw TVControlError.unreachable }
        busy = true
        defer { busy = false }
        requestID += 1
        let id = requestID
        guard let url = URL(string: "http://\(host)/sony/\(service)") else { throw TVControlError.invalidResponse }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 3)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "method": method, "params": [], "id": id, "version": "1.0"
        ])
        let (data, response) = try await session.data(for: request, atMost: 128_000)
        guard !closed, ownsAndroidSession(), !Task.isCancelled else { throw CancellationError() }
        guard let http = response as? HTTPURLResponse, http.url == url else { throw TVControlError.invalidResponse }
        if http.statusCode == 401 || http.statusCode == 403 {
            throw TVControlError.permissionDenied("Sony REST inspection requires authorization.")
        }
        guard http.statusCode == 200, data.count <= 128_000,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let returnedID = root["id"] as? NSNumber,
              CFGetTypeID(returnedID) != CFBooleanGetTypeID(),
              returnedID.stringValue == String(id) else { throw TVControlError.invalidResponse }
        if let _ = root["error"] { throw TVControlError.rejected(status: nil, message: "Sony REST inspection was rejected.") }
        guard let result = root["result"] as? [Any] else { throw TVControlError.invalidResponse }
        return result
    }
}

// Stateless delegate: no mutable shared fields.
private final class SonyNoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        completionHandler(.cancelAuthenticationChallenge, nil)
    }
}
#endif

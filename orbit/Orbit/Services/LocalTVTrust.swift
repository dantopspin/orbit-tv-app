import CryptoKit
import Foundation
import Security

// Samsung and LG TVs sign their own certificates, so nobody outside the home
// can vouch for them. Orbit remembers the key a TV used when it was paired, and
// checks it before sending the saved pairing again.

/// The remembered key of one TV. Kept apart from the pairing itself, so
/// pairings saved by older versions keep working and get a key next time.
struct TVKeyPin: Codable, Equatable {
    /// Two changes this close together mean the TV renews its own key.
    static let renewalWindow: TimeInterval = 7 * 24 * 60 * 60

    var key: String?
    var changes = 0
    var changedAt: Date?

    /// Some TVs may make a new key on their own. Asking to pair after each one
    /// would be worse than not checking, so Orbit stops checking those.
    var renewsItself: Bool { changes >= 2 }

    mutating func keyChanged(at now: Date = Date()) {
        let isRecent = changedAt.map { now.timeIntervalSince($0) < Self.renewalWindow } ?? false
        changes = isRecent ? changes + 1 : 1
        changedAt = now
        key = nil
    }

    static func load(platform: TVPlatform, deviceID: String) -> TVKeyPin {
        (try? PairingCredentialStore.load(TVKeyPin.self, platform: platform, deviceID: account(deviceID))) ?? TVKeyPin()
    }

    func save(platform: TVPlatform, deviceID: String) {
        try? PairingCredentialStore.save(self, platform: platform, deviceID: Self.account(deviceID))
    }

    static func remove(platform: TVPlatform, deviceID: String) {
        PairingCredentialStore.remove(platform: platform, deviceID: account(deviceID))
    }

    private static func account(_ deviceID: String) -> String { "\(deviceID).tls-key" }
}

/// Accepts the self-signed certificate of one TV on the home network.
final class LocalTVTrust: NSObject, URLSessionDelegate, @unchecked Sendable {
    static let changedMessage =
        "Your TV’s security key changed. Orbit stopped before sending your saved pairing. This can happen after a TV update or reset. If that’s what happened, tap Reconnect and allow Orbit on the TV."

    private let host: String
    private let lock = NSLock()
    private var expected: String?
    private var seen: String?
    private var refused = false

    init(host: String) {
        self.host = host
    }

    /// Checks the TV from here on. Without a saved pairing there is nothing to
    /// protect yet, so any key is accepted and remembered.
    func expect(_ platform: TVPlatform, deviceID: String, hasPairing: Bool) {
        let pin = TVKeyPin.load(platform: platform, deviceID: deviceID)
        expect(key: hasPairing && !pin.renewsItself ? pin.key : nil)
    }

    func expect(key: String?) {
        lock.withLock {
            expected = key
            refused = false
        }
    }

    /// Remembers the key of a TV that just accepted Orbit.
    func remember(_ platform: TVPlatform, deviceID: String) {
        guard let seen = lock.withLock({ seen }) else { return }
        var pin = TVKeyPin.load(platform: platform, deviceID: deviceID)
        guard pin.key != seen else { return }
        pin.key = seen
        pin.save(platform: platform, deviceID: deviceID)
    }

    /// The reason to give when the TV was turned away for its key. The saved
    /// pairing is dropped, so the next try asks on the TV again.
    func refusal(_ platform: TVPlatform, deviceID: String) -> TVControlError? {
        guard lock.withLock({ refused }) else { return nil }
        var pin = TVKeyPin.load(platform: platform, deviceID: deviceID)
        pin.keyChanged()
        pin.save(platform: platform, deviceID: deviceID)
        PairingCredentialStore.remove(platform: platform, deviceID: deviceID)
        expect(key: nil)
        return .permissionDenied(Self.changedMessage)
    }

    func accepts(key: String?) -> Bool {
        lock.withLock {
            if let expected, key != expected {
                refused = true
                return false
            }
            seen = key
            return true
        }
    }

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              space.host == host, Self.isPrivateIPv4(host), let trust = space.serverTrust else {
            return completionHandler(.performDefaultHandling, nil)
        }
        guard accepts(key: Self.fingerprint(of: trust)) else {
            return completionHandler(.cancelAuthenticationChallenge, nil)
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }

    /// The key rather than the whole certificate: renewing a certificate's
    /// dates keeps the key.
    private static func fingerprint(of trust: SecTrust) -> String? {
        guard let key = SecTrustCopyKey(trust),
              let data = SecKeyCopyExternalRepresentation(key, nil) as Data? else { return nil }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func isPrivateIPv4(_ value: String) -> Bool {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false).map { UInt8($0) }
        guard parts.count == 4, let a = parts[0], let b = parts[1], parts[2] != nil, parts[3] != nil else { return false }
        return a == 10 || (a == 172 && (16...31).contains(b)) || (a == 192 && b == 168) || (a == 169 && b == 254)
    }
}

/// The largest answers Orbit reads from a TV. Real ones are far smaller.
enum TVMessageLimit {
    /// One message on the control connection. An LG app list is the biggest.
    static let message = 1_048_576
    /// LG's navigation connection only ever answers with a few words.
    static let pointer = 65_536
    /// All the messages waiting to be read, together.
    static let waiting = 2_097_152
}

extension URLSession {
    /// Like `data(for:)`, but hangs up as soon as the answer gets too long
    /// instead of reading all of it first.
    nonisolated func data(for request: URLRequest, atMost limit: Int) async throws -> (Data, URLResponse) {
        let (bytes, response) = try await bytes(for: request)
        var data = Data()
        guard response.expectedContentLength <= Int64(limit) else {
            bytes.task.cancel()
            throw TVControlError.invalidResponse
        }
        for try await byte in bytes {
            guard data.count < limit else {
                bytes.task.cancel()
                throw TVControlError.invalidResponse
            }
            data.append(byte)
        }
        return (data, response)
    }
}

/// The requests to one TV. A request starts a moment after it was asked for,
/// and iOS ends the whole app when its session was closed in that moment. So
/// closing stops every request at once, but lets go of the session only when
/// the last one is over.
@MainActor
final class TVRequestSession {
    private let session: URLSession
    private let isOwned: Bool
    private var requests: [UUID: Task<(Data, URLResponse), Error>] = [:]
    private(set) var isClosed = false

    /// `isOwned` is false for a session that somebody else closes.
    init(_ session: URLSession, isOwned: Bool = true) {
        self.session = session
        self.isOwned = isOwned
    }

    deinit { if isOwned { session.invalidateAndCancel() } }

    func data(for request: URLRequest, atMost limit: Int) async throws -> (Data, URLResponse) {
        try Task.checkCancellation()
        guard !isClosed else { throw CancellationError() }
        let id = UUID(), session = session
        let work = Task { try await session.data(for: request, atMost: limit) }
        requests[id] = work
        defer {
            requests[id] = nil
            closeWhenDone()
        }
        return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }

    func close() {
        isClosed = true
        requests.values.forEach { $0.cancel() }
        closeWhenDone()
    }

    private func closeWhenDone() {
        if isClosed, isOwned, requests.isEmpty { session.invalidateAndCancel() }
    }
}

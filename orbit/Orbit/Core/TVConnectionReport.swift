import Foundation

/// The steps of one connection, in the order they are proven.
enum TVConnectionStage: Int, CaseIterable, Comparable, Sendable {
    case permission, discovery, network, identity, negotiation, pairing, capabilities, connected

    var title: String {
        switch self {
        case .permission: "Local Network access"
        case .discovery: "Finding the TV"
        case .network: "Reaching the TV"
        case .identity: "Checking which TV it is"
        case .negotiation: "Talking to its remote service"
        case .pairing: "Permission from the TV"
        case .capabilities: "Reading what it can do"
        case .connected: "Connected"
        }
    }

    static func < (first: Self, second: Self) -> Bool { first.rawValue < second.rawValue }
}

/// How far the last attempt to connect came, and where it stopped. Like the
/// event log, it has no room for a name, an address, a code or typed text.
struct TVConnectionReport: Equatable, Sendable {
    struct Failure: Equatable, Sendable {
        let stage: TVConnectionStage
        /// Something said so. Silence has many reasons, so it proves nothing.
        let isConfirmed: Bool
    }

    enum Search: Equatable, Sendable { case notNeeded, found, notFound }

    let platform: TVPlatform
    /// The last step that was proven.
    private(set) var reached: TVConnectionStage?
    private(set) var failure: Failure?
    /// Looking for a saved TV that no longer answers at its address.
    var search = Search.notNeeded
    private(set) var isWaitingForCode = false
    /// Milliseconds each step took after the one before it.
    private(set) var durations: [TVConnectionStage: Int] = [:]
    private var lastTime: TimeInterval

    init(platform: TVPlatform, at time: TimeInterval) {
        self.platform = platform
        lastTime = time
    }

    /// A step that is proven also proves every step before it.
    mutating func reach(_ stage: TVConnectionStage, at time: TimeInterval) {
        guard failure == nil, reached.map({ stage > $0 }) ?? true else { return }
        reached = stage
        if stage >= .pairing { isWaitingForCode = false }
        durations[stage] = Int(((time - lastTime) * 1000).rounded())
        lastTime = time
    }

    mutating func waitForCode(at time: TimeInterval) {
        reach(.negotiation, at: time)
        isWaitingForCode = true
    }

    /// Later evidence, such as a closer look at the address, may replace a
    /// guess but never something that was confirmed.
    mutating func fail(_ problem: TVConnectionProblem) {
        guard failure?.isConfirmed != true else { return }
        isWaitingForCode = false
        failure = Self.failure(for: problem, after: reached)
    }

    static func failure(for problem: TVConnectionProblem, after reached: TVConnectionStage?) -> Failure {
        switch problem {
        case .localNetworkOff: return Failure(stage: .permission, isConfirmed: true)
        case .noNetwork: return Failure(stage: .network, isConfirmed: true)
        case .otherDevice: return Failure(stage: .identity, isConfirmed: true)
        case .notReady, .incompatible: return Failure(stage: .negotiation, isConfirmed: true)
        case .notAllowed: return Failure(stage: .pairing, isConfirmed: true)
        case .unreachable, .asleep:
            let next = reached.flatMap { TVConnectionStage(rawValue: $0.rawValue + 1) } ?? reached ?? .network
            return Failure(stage: max(next, .network), isConfirmed: false)
        }
    }

    // MARK: Words for Share Diagnostics

    var text: String {
        var lines = TVConnectionStage.allCases.map { "\($0.rawValue + 1). \($0.title): \(result(of: $0))" }
        if let advice { lines.append("Worth trying: \(advice)") }
        return lines.joined(separator: "\n")
    }

    private func result(of stage: TVConnectionStage) -> String {
        if let failure, failure.stage == stage {
            if reached == .connected { return "OK, but the connection ended later" }
            return failure.isConfirmed ? "stopped here" : "no answer, reason not known"
        }
        // The saved address is used without searching, so nothing was proven.
        if stage == .discovery {
            switch search {
            case .notNeeded: return "used the saved address"
            case .found: return "found at a new address"
            case .notFound: return "searched, not found"
            }
        }
        if stage == .pairing, isWaitingForCode { return "waiting for the code" }
        guard let reached, stage <= reached else { return "not reached" }
        return durations[stage].map { "OK, \($0) ms" } ?? "OK"
    }

    /// Only settings that Orbit already names elsewhere.
    var advice: String? {
        guard let failure, reached != .connected else { return nil }
        switch failure.stage {
        case .permission: return "On the iPhone, turn on Settings → Privacy & Security → Local Network → Orbit."
        case .discovery, .network:
            return "Turn the TV on and check that it is on the same Wi-Fi, not on a guest network."
        case .identity: return "Another device has the TV’s old address. Turn the TV on, then use Find TV Again."
        case .negotiation, .capabilities, .connected: return serviceAdvice
        case .pairing: return pairingAdvice
        }
    }

    private var serviceAdvice: String {
        switch platform {
        case .androidTV: "Restart the TV or box, and check in its app settings that Android TV Remote Service is enabled."
        case .panasonic: "On the TV, check Menu → Network → TV Remote App Settings."
        case .vestel: "On the TV, check that Virtual Remote is on."
        default: "Restart the TV, wait until it has started, then tap Reconnect."
        }
    }

    private var pairingAdvice: String {
        switch platform {
        case .samsung:
            "On the TV, open External Device Manager → Device Connection Manager → Device List, remove Orbit, then tap Reconnect and choose Allow."
        case .lgWebOS: "Tap Reconnect and accept the question on the TV."
        case .androidTV, .vizio: "Tap Reconnect and enter the new code the TV shows."
        case .panasonic, .vestel: serviceAdvice
        default: "Tap Reconnect, then look at the TV for a question."
        }
    }
}

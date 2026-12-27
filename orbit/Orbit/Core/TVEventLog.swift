import Foundation

/// What happened to the connection lately, for Share Diagnostics. It can only
/// hold these events, never a name, an address, a code or typed text.
struct TVEventLog: Equatable, Sendable {
    enum Event: Equatable, Sendable {
        case connecting
        case connected(milliseconds: Int)
        case needsPairing, paired, pairingFailed
        case problem(TVConnectionProblem)
        case pressFailed
        case otherTV
        case leftOrbit, backInOrbit
        case networkLost, networkBack

        var text: String {
            switch self {
            case .connecting: "connecting"
            case .connected(let milliseconds): "connected in \(milliseconds) ms"
            case .needsPairing: "waiting to be paired"
            case .paired: "paired"
            case .pairingFailed: "pairing failed"
            case .problem(let problem): "no connection: \(problem.rawValue)"
            case .pressFailed: "a press failed"
            case .otherTV: "changed TV"
            case .leftOrbit: "left Orbit"
            case .backInOrbit: "back in Orbit"
            case .networkLost: "network lost"
            case .networkBack: "network back"
            }
        }
    }

    private static let mostEvents = 40
    private static let mostPresses = 100

    private(set) var events: [(time: TimeInterval, event: Event)] = []
    private var presses: [TimeInterval] = []

    mutating func add(_ event: Event, at time: TimeInterval) {
        // A TV that stays off fails the same way for hours.
        if case .problem = event, events.last(where: { $0.event != .connecting })?.event == event {
            if events.last?.event == .connecting { events.removeLast() }
            return
        }
        events.append((time, event))
        events.removeFirst(max(events.count - Self.mostEvents, 0))
    }

    mutating func sent(took seconds: TimeInterval) {
        presses.append(seconds)
        presses.removeFirst(max(presses.count - Self.mostPresses, 0))
    }

    /// How long presses took to be sent, the usual one and the slowest.
    var pressTimes: String {
        guard !presses.isEmpty else { return "none yet" }
        let sorted = presses.sorted().map { Int(($0 * 1000).rounded()) }
        return "\(sorted.count) sent, usually \(sorted[sorted.count / 2]) ms, slowest \(sorted[sorted.count - 1]) ms"
    }

    func text(now: TimeInterval) -> String {
        guard !events.isEmpty else { return "none" }
        return events.map { "\(Int((now - $0.time).rounded())) s ago: \($0.event.text)" }.joined(separator: "\n")
    }

    static func == (first: Self, second: Self) -> Bool {
        first.presses == second.presses && first.events.map(\.event) == second.events.map(\.event) &&
            first.events.map(\.time) == second.events.map(\.time)
    }
}

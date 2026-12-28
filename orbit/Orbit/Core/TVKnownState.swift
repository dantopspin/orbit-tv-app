import Foundation

// What Orbit knows about the TV, and how well. A TV that stops answering isn't
// "off", and a sent press isn't proof that the TV did it.

/// How much a piece of news about the TV can be trusted.
enum TVKnowledge: Equatable, Sendable {
    /// The TV said so during this connection.
    case confirmed
    /// Follows from what Orbit asked for. The TV didn't say so.
    case estimated
    /// The TV said so before the connection was lost.
    case stale
    case unknown
}

/// How far a command got.
enum TVDelivery: Int, Comparable, Sendable {
    /// Waiting on the iPhone.
    case queued
    /// Left the iPhone.
    case transmitted
    /// The TV answered that it has the command.
    case acknowledged
    /// The TV then reported the change.
    case verified

    static func < (first: Self, second: Self) -> Bool { first.rawValue < second.rawValue }
}

enum TVPlayback: Equatable, Sendable {
    case playing, paused, stopped
}

enum TVLinkQuality: Equatable, Sendable {
    case unknown, good, slow
}

/// The last command and what became of it.
struct TVCommandRecord: Equatable, Sendable {
    let command: RemoteCommand
    let sentAt: TimeInterval
    fileprivate(set) var delivery: TVDelivery

    /// A change much later has another cause, such as the TV's own remote.
    static let proofWindow: TimeInterval = 3

    fileprivate func isProven(from old: TVLiveState, to new: TVLiveState) -> Bool {
        switch command {
        case .volumeUp: Self.rose(old.volume, new.volume)
        case .volumeDown: Self.rose(new.volume, old.volume)
        case .mute: old.muted != nil && new.muted != nil && old.muted != new.muted
        case .power: old.powerState != nil && new.powerState != nil && old.powerState != new.powerState
        case .play: old.playback != .playing && new.playback == .playing
        case .pause: old.playback != .paused && new.playback == .paused
        default: false
        }
    }

    private static func rose(_ first: Int?, _ second: Int?) -> Bool {
        guard let first, let second else { return false }
        return second > first
    }
}

/// Everything known about one TV. Kept after a lost connection, marked stale.
struct TVKnownState: Equatable, Sendable {
    enum Field: CaseIterable, Sendable {
        case power, volume, muted, input, foregroundApp, playback
    }

    let deviceID: String?
    /// The best value for each field, whatever it is worth.
    private(set) var values = TVLiveState()
    private(set) var isInContact = false
    /// When the TV last reported or answered something.
    private(set) var lastHeard: TimeInterval?
    private(set) var lastCommand: TVCommandRecord?

    private var reported: Set<Field> = []
    private var estimated: Set<Field> = []
    private var lastReport = TVLiveState()
    private var answerTimes: [TimeInterval] = []
    /// When each field last changed or was guessed.
    private var newsTimes: [Field: TimeInterval] = [:]
    /// Fields the TV only told because Orbit asked. Nothing says when those
    /// change, such as by the TV's own remote.
    private var askedFields: [Field: TimeInterval] = [:]

    /// How long an answer counts without a newer one.
    static let answerLifetime: TimeInterval = 75

    init(deviceID: String? = nil) { self.deviceID = deviceID }

    func knowledge(of field: Field) -> TVKnowledge {
        if estimated.contains(field) { return isInContact ? .estimated : .stale }
        guard reported.contains(field) else { return .unknown }
        return isInContact ? .confirmed : .stale
    }

    /// Only what the TV itself said during this connection. The remote shows
    /// nothing else as fact.
    var confirmed: TVLiveState {
        guard isInContact else { return TVLiveState() }
        var result = values
        for field in Field.allCases where knowledge(of: field) != .confirmed {
            Self.copy(field, from: TVLiveState(), to: &result)
        }
        return result
    }

    /// A few slow answers in a row say more than one.
    var linkQuality: TVLinkQuality {
        guard isInContact, answerTimes.count >= 3 else { return .unknown }
        return answerTimes.sorted()[answerTimes.count / 2] > 0.6 ? .slow : .good
    }

    mutating func connected(with report: TVLiveState, at time: TimeInterval) {
        isInContact = true
        lastHeard = time
        reported = []
        estimated = []
        values = TVLiveState()
        lastReport = TVLiveState()
        newsTimes = [:]
        askedFields = [:]
        self.report(report, at: time)
    }

    /// The TV's own report. A TV that sends everything each time repeats old
    /// news, which must not replace what was learned since.
    mutating func report(_ new: TVLiveState, at time: TimeInterval) {
        guard isInContact else { return }
        let before = confirmed
        for field in Field.allCases where !Self.isSame(field, new, lastReport) {
            Self.copy(field, from: new, to: &values)
            estimated.remove(field)
            newsTimes[field] = time
            askedFields[field] = nil
            if Self.isKnown(field, new) { reported.insert(field) } else { reported.remove(field) }
        }
        values.apps = new.apps
        values.inputs = new.inputs
        values.soundOutput = new.soundOutput
        lastReport = new
        lastHeard = time
        prove(since: before, at: time)
    }

    /// An answer to Orbit's own question, so every value in it is fresh.
    /// What the TV left out is no longer known. News that came after the
    /// question is newer than the answer.
    mutating func answered(_ new: TVLiveState, askedAt: TimeInterval = .infinity, at time: TimeInterval) {
        guard isInContact else { return }
        let before = confirmed
        for field in Field.allCases where newsTimes[field].map({ $0 <= askedAt }) ?? true {
            if Self.isKnown(field, new) {
                Self.copy(field, from: new, to: &values)
                estimated.remove(field)
                reported.insert(field)
                askedFields[field] = time
            } else if reported.contains(field), !estimated.contains(field) {
                Self.copy(field, from: new, to: &values)
                reported.remove(field)
                askedFields[field] = nil
            }
        }
        lastHeard = time
        prove(since: before, at: time)
    }

    var hasAnswers: Bool { !askedFields.isEmpty }

    /// The TV stopped answering, which doesn't say that it is off. But what it
    /// said a while ago can't be shown as fact any more.
    mutating func forgetOldAnswers(at time: TimeInterval) {
        for (field, answered) in askedFields where time - answered > Self.answerLifetime {
            askedFields[field] = nil
            guard !estimated.contains(field) else { continue }
            Self.copy(field, from: TVLiveState(), to: &values)
            reported.remove(field)
        }
    }

    /// The TV took a request, but doesn't say what it did.
    mutating func estimate(_ field: Field, at time: TimeInterval, _ change: (inout TVLiveState) -> Void) {
        guard isInContact else { return }
        var next = values
        change(&next)
        // The TV may have confirmed it already.
        if knowledge(of: field) == .confirmed, Self.isSame(field, next, values) { return }
        values = next
        estimated.insert(field)
        newsTimes[field] = time
    }

    mutating func sent(_ command: RemoteCommand, delivery: TVDelivery, took: TimeInterval, at time: TimeInterval) {
        guard isInContact else { return }
        lastCommand = TVCommandRecord(command: command, sentAt: time, delivery: delivery)
        if delivery >= .acknowledged {
            lastHeard = time
            answerTimes = Array((answerTimes + [took]).suffix(5))
        }
        // A TV that reports what is playing needs no guess.
        guard knowledge(of: .playback) != .confirmed else { return }
        switch command {
        case .play: estimate(.playback, at: time) { $0.playback = .playing }
        case .pause: estimate(.playback, at: time) { $0.playback = .paused }
        default: break
        }
    }

    mutating func lostContact() {
        isInContact = false
        answerTimes = []
    }

    private mutating func prove(since before: TVLiveState, at time: TimeInterval) {
        guard let command = lastCommand, command.delivery < .verified,
              time - command.sentAt <= TVCommandRecord.proofWindow,
              command.isProven(from: before, to: confirmed) else { return }
        lastCommand?.delivery = .verified
    }

    private static func isKnown(_ field: Field, _ state: TVLiveState) -> Bool {
        !isSame(field, state, TVLiveState())
    }

    private static func isSame(_ field: Field, _ first: TVLiveState, _ second: TVLiveState) -> Bool {
        switch field {
        case .power: first.powerState == second.powerState
        case .volume: first.volume == second.volume
        case .muted: first.muted == second.muted
        case .input: first.inputID == second.inputID
        case .foregroundApp: first.foregroundAppID == second.foregroundAppID
        case .playback: first.playback == second.playback
        }
    }

    private static func copy(_ field: Field, from source: TVLiveState, to target: inout TVLiveState) {
        switch field {
        case .power: target.powerState = source.powerState
        case .volume: target.volume = source.volume
        case .muted: target.muted = source.muted
        case .input: target.inputID = source.inputID
        case .foregroundApp: target.foregroundAppID = source.foregroundAppID
        case .playback: target.playback = source.playback
        }
    }
}

// MARK: Rules for commands

/// How long a press may wait and how many may wait with it.
struct RemoteCommandPolicy: Equatable, Sendable {
    /// Seconds. A later press does something nobody wants any more.
    let lifetime: TimeInterval
    /// More of the same press than this can't be meant.
    let mostWaiting: Int

    static func of(_ command: RemoteCommand) -> Self {
        switch command {
        case .up, .down, .left, .right: Self(lifetime: 2, mostWaiting: 8)
        case .volumeUp, .volumeDown: Self(lifetime: 4, mostWaiting: 15)
        // A second press would undo the first.
        case .power: Self(lifetime: 4, mostWaiting: 1)
        default: Self(lifetime: 4, mostWaiting: 6)
        }
    }
}

extension RemoteCommand {
    /// A volume, mute, power or playback press changes something the TV can
    /// be asked about.
    var changesReadableState: Bool {
        switch self {
        case .power, .volumeUp, .volumeDown, .mute, .play, .pause: true
        default: false
        }
    }
}

// MARK: Reconnecting

/// Why Orbit has no connection. Only what there is evidence for: when nothing
/// answers, it stays `unreachable`, because a TV that is off, on another
/// network or blocked by the router looks the same from here.
enum TVConnectionProblem: String, Equatable, Sendable {
    /// The TV said it was turning off before it went quiet.
    case asleep
    case unreachable
    /// The TV answered that Orbit may not connect, or forgot it.
    case notAllowed
    case incompatible
    /// iOS itself says that Orbit may not use the local network.
    case localNetworkOff
    /// The iPhone has no way to reach any address right now.
    case noNetwork
    /// Something answers at the TV's address, but not the service Orbit uses.
    case notReady
    /// The device at the TV's address proved to be another one.
    case otherDevice

    static let localNetworkMessage =
        "Local Network access is off. Enable it in Settings, then return to Orbit."
    static let noNetworkMessage =
        "Waiting for network. Orbit will reconnect when the network returns."
    static let otherDeviceMessage =
        "Another device answered. Your TV may have a new address. Turn it on and Orbit will look for it."

    /// What to tell the user, when this says more than the error did.
    var message: String? {
        switch self {
        case .localNetworkOff: Self.localNetworkMessage
        case .noNetwork: Self.noNetworkMessage
        case .otherDevice: Self.otherDeviceMessage
        case .notReady:
            "Your TV isn’t ready. It answered, but its remote service didn’t. It may still be starting or on standby. If this stays, restart the TV."
        case .asleep, .unreachable, .notAllowed, .incompatible: nil
        }
    }

    /// One look at the TV's address says more than a failed connection.
    /// It never overrules what is already known.
    func refined(by answer: TVAddressAnswer) -> TVConnectionProblem {
        guard self == .unreachable || self == .asleep else { return self }
        switch answer {
        case .denied: return .localNetworkOff
        case .noNetwork: return .noNetwork
        case .open, .refused: return self == .asleep ? .asleep : .notReady
        case .silent: return self
        }
    }
}

/// What one connection attempt to an address showed.
enum TVAddressAnswer: Sendable {
    case open
    /// A device is there and said no.
    case refused
    case denied
    case noNetwork
    /// Nothing. This has many reasons, and Orbit can't tell them apart.
    case silent
}

/// When to try again. A sleeping TV is tried less often, to save battery.
enum TVReconnectPolicy {
    static func delay(attempt: Int, isAsleep: Bool) -> TimeInterval {
        let delays: [TimeInterval] = isAsleep ? [3, 8, 15, 30] : [1, 2, 5, 10, 30]
        return delays[min(max(attempt, 0), delays.count - 1)]
    }

    /// The pause before searching the whole network again for a TV that moved.
    static func searchPause(searches: Int) -> TimeInterval {
        min(30 * pow(2, Double(min(max(searches, 1), 5) - 1)), 300)
    }
}

import Foundation

/// What the Watch asks the iPhone to do.
enum WatchRequest: Codable, Equatable {
    /// Send the current TV and apps.
    case refresh
    /// A `RemoteCommand` raw value, for the TV the Watch was showing.
    case press(String, tvID: String?)
    case open(OrbitSnapshot.App, tvID: String)
}

/// A request with a number and a time, so the iPhone can tell a new press from
/// one that was delivered twice or much too late.
struct WatchEnvelope: Codable, Equatable {
    var id = UUID()
    var sentAt = Date.now
    let request: WatchRequest
}

/// Decides which of the Watch's requests still count.
struct WatchInbox {
    enum Verdict { case run, repeated, late }

    /// The Watch and iPhone share the time to well within this.
    static let lifetime: TimeInterval = 8
    private var seen: [UUID] = []

    mutating func check(_ envelope: WatchEnvelope, now: Date = .now) -> Verdict {
        guard !seen.contains(envelope.id) else { return .repeated }
        seen = Array((seen + [envelope.id]).suffix(32))
        // Asking what's on the iPhone does no harm, however late.
        if envelope.request == .refresh { return .run }
        return now.timeIntervalSince(envelope.sentAt) > Self.lifetime ? .late : .run
    }
}

/// Answers the Watch. A request that arrives twice runs once, and both get
/// the same answer: a second "done" would hide that the first one failed.
@MainActor
final class WatchDesk {
    private var inbox = WatchInbox()
    private var answers: [(id: UUID, reply: Task<WatchReply?, Never>)] = []

    /// Nil when the request came too late.
    func answer(
        _ envelope: WatchEnvelope, now: Date = .now, by work: @escaping @MainActor (WatchRequest) async -> WatchReply
    ) async -> WatchReply? {
        let verdict = inbox.check(envelope, now: now)
        if let first = answers.first(where: { $0.id == envelope.id }) { return await first.reply.value }
        let reply = Task { @MainActor in verdict == .run ? await work(envelope.request) : nil }
        answers = Array((answers + [(envelope.id, reply)]).suffix(32))
        return await reply.value
    }
}

/// Decides which of the iPhone's news still counts. It arrives in two ways, as
/// an answer and in the background, and the slower one can be older.
struct WatchNews {
    /// When the iPhone made what the Watch shows.
    private(set) var latest: Date?

    init(latest: Date? = nil) { self.latest = latest }

    /// News without a time comes from an older Orbit on the iPhone, where all
    /// of it counts.
    mutating func accepts(_ madeAt: Date?, now: Date = .now) -> Bool {
        guard let madeAt else { return true }
        // A time that hasn't come yet was made before the clock was set back.
        // Holding on to it would turn away everything until then.
        if let latest, madeAt < latest, latest <= now.addingTimeInterval(1) { return false }
        latest = madeAt
        return true
    }
}

struct WatchReply: Codable, Equatable {
    enum Problem: String, Codable {
        case noTV, noAnswer, other
    }

    var snapshot: OrbitSnapshot
    var problem: Problem?
    /// Why, in words, when the problem is `other`.
    var message: String?
    /// Whether something is playing, when the TV says so.
    var isPlaying: Bool?
    /// When the snapshot was made.
    var madeAt: Date? = .now
}

enum WatchWire {
    static let snapshotKey = "snapshot"
    static let madeAtKey = "madeAt"

    static func encode<Value: Encodable>(_ value: Value) -> Data {
        (try? JSONEncoder().encode(value)) ?? Data()
    }

    static func decode<Value: Decodable>(_ type: Value.Type, from data: Data) -> Value? {
        try? JSONDecoder().decode(type, from: data)
    }
}

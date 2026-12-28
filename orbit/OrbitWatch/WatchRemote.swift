import Foundation
import Observation
import WatchConnectivity
import WatchKit

/// The Watch's remote. A Watch app can't open the connections TVs need, so
/// every press goes to the iPhone app, which is paired with the TV already.
@MainActor
@Observable
final class WatchRemote: NSObject {
    enum Problem: Equatable {
        case noPhone
        case noTV
        case noAnswer
        case other(String)
    }

    private(set) var snapshot: OrbitSnapshot
    private(set) var problem: Problem?
    private(set) var isRetrying = false
    /// Nothing known yet: the iPhone hasn't answered since Orbit was installed.
    var isWaitingForPhone: Bool { snapshot.tvID == nil && problem == nil }

    /// TVs have a Play and a Pause key, the Watch one button for both. The
    /// first press pauses: usually something is playing.
    @ObservationIgnored private var nextIsPlay = false
    /// Requests the iPhone hasn't answered yet.
    @ObservationIgnored private var unanswered: Set<UUID> = []
    /// The question for the current TV that is still open. One is enough.
    @ObservationIgnored private var openRefresh: UUID?
    @ObservationIgnored private var news: WatchNews

    private static let savedKey = "snapshot"
    private static let madeAtKey = "snapshotMadeAt"

    override init() {
        let saved = UserDefaults.standard.data(forKey: Self.savedKey)
        snapshot = saved.flatMap { WatchWire.decode(OrbitSnapshot.self, from: $0) } ?? OrbitSnapshot()
        news = WatchNews(latest: UserDefaults.standard.object(forKey: Self.madeAtKey) as? Date)
        super.init()
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    func press(_ button: String) {
        // The iPhone answers one at a time. Presses piling up behind a slow
        // TV would all arrive late.
        guard unanswered.count < 6 else { return }
        WKInterfaceDevice.current().play(.click)
        send(.press(button, tvID: snapshot.tvID))
    }

    func playPause() {
        press(nextIsPlay ? "play" : "pause")
        nextIsPlay.toggle()
    }

    func open(_ app: OrbitSnapshot.App) {
        guard unanswered.count < 6, let tvID = snapshot.tvID else { return }
        WKInterfaceDevice.current().play(.click)
        send(.open(app, tvID: tvID))
    }

    /// Asks the iPhone for the current TV. It doesn't touch the TV itself.
    func refresh() {
        guard WCSession.default.activationState == .activated else { return }
        guard !WCSession.default.isReachable else { return send(.refresh) }
        // Just after opening, the Watch may need a moment to find the iPhone.
        Task {
            try? await Task.sleep(for: .seconds(2))
            send(.refresh)
        }
    }

    func tryAgain() {
        isRetrying = true
        refresh()
    }

    private func send(_ request: WatchRequest) {
        let session = WCSession.default
        guard session.activationState == .activated, session.isReachable else {
            return show(.noPhone)
        }
        if request == .refresh, openRefresh != nil { return }
        let id = UUID()
        if request == .refresh { openRefresh = id }
        unanswered.insert(id)
        session.sendMessageData(WatchWire.encode(WatchEnvelope(id: id, request: request))) { [weak self] data in
            Task { @MainActor in self?.receive(WatchWire.decode(WatchReply.self, from: data), to: id) }
        } errorHandler: { [weak self] _ in
            Task { @MainActor in self?.giveUp(on: id) }
        }
        // The iPhone may take a while to reach a TV, but only answers late
        // to a plain question when something is wrong.
        let limit: Duration = request == .refresh ? .seconds(10) : .seconds(30)
        Task { [weak self] in
            try? await Task.sleep(for: limit)
            self?.giveUp(on: id)
        }
    }

    private func giveUp(on id: UUID) {
        guard unanswered.remove(id) != nil else { return }
        if openRefresh == id { openRefresh = nil }
        show(.noPhone)
    }

    private func receive(_ reply: WatchReply?, to id: UUID) {
        unanswered.remove(id)
        if openRefresh == id { openRefresh = nil }
        guard let reply else { return show(.other("Update Orbit on your iPhone.")) }
        // A late answer can be older than what came in the meantime.
        if keep(reply.snapshot, madeAt: reply.madeAt), let isPlaying = reply.isPlaying { nextIsPlay = !isPlaying }
        switch reply.problem {
        case nil:
            problem = nil
            isRetrying = false
        case .noTV: show(.noTV)
        case .noAnswer: show(.noAnswer)
        case .other: show(.other(reply.message ?? "The TV didn’t accept that."))
        }
    }

    private func show(_ newProblem: Problem) {
        if problem != newProblem, newProblem != .noTV { WKInterfaceDevice.current().play(.failure) }
        problem = newProblem
        isRetrying = false
    }

    /// Returns whether this was news.
    @discardableResult
    private func keep(_ newSnapshot: OrbitSnapshot, madeAt: Date?) -> Bool {
        guard news.accepts(madeAt) else { return false }
        UserDefaults.standard.set(news.latest, forKey: Self.madeAtKey)
        guard snapshot != newSnapshot else { return true }
        snapshot = newSnapshot
        UserDefaults.standard.set(WatchWire.encode(newSnapshot), forKey: Self.savedKey)
        return true
    }
}

extension WatchRemote: WCSessionDelegate {
    nonisolated func session(
        _ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?
    ) {
        Task { @MainActor in self.refresh() }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext context: [String: Any]) {
        guard let data = context[WatchWire.snapshotKey] as? Data,
              let snapshot = WatchWire.decode(OrbitSnapshot.self, from: data) else { return }
        let madeAt = context[WatchWire.madeAtKey] as? Date
        Task { @MainActor in
            guard self.keep(snapshot, madeAt: madeAt) else { return }
            if self.problem == .noTV, snapshot.tvID != nil { self.problem = nil }
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        guard session.isReachable else { return }
        Task { @MainActor in if self.problem == .noPhone { self.refresh() } }
    }
}

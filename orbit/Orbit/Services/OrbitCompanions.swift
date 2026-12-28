import Foundation
import UIKit
import WatchConnectivity
import WidgetKit

// Keeps the widgets and the Watch app up to date, and does what they ask.

extension AppModel {
    /// What the widgets and the Watch show right now.
    var companionSnapshot: OrbitSnapshot {
        guard let device = deviceStore.selectedDevice,
              TVPlatformAvailability.isEnabled(device.platform) else {
            return OrbitSnapshot(isPro: purchases.isPremium)
        }
        return OrbitSnapshot(
            tvID: device.id,
            tvName: device.roomName ?? device.name,
            isPro: purchases.isPremium,
            apps: favorites.favorites(for: device.id, kind: .app).map {
                OrbitSnapshot.App(id: $0.targetID, name: $0.name)
            },
            missingButtons: Self.missingButtons(device.capabilities)
        )
    }

    /// The same rule the remote uses to leave a button out. Nothing is known
    /// about a TV without any capabilities, so it keeps every button.
    static func missingButtons(_ capabilities: Set<TVCapability>) -> [String]? {
        guard !capabilities.isEmpty else { return nil }
        let buttons: [(TVCapability, [RemoteCommand])] = [
            (.power, [.power]),
            (.volume, [.volumeUp, .volumeDown]),
            (.mute, [.mute]),
            (.playback, [.rewind, .play, .pause, .fastForward])
        ]
        let missing = buttons.filter { !capabilities.contains($0.0) }.flatMap(\.1).map(\.rawValue)
        return missing.isEmpty ? nil : missing
    }

    /// A tap that waited longer than this behind a slow TV is dropped.
    static let companionLifetime: TimeInterval = 6

    func pressFromWidget(_ button: String, tvID: String? = nil) async {
        guard let command = RemoteCommand(rawValue: button) else { return }
        // One step is hard to hear, so a widget tap counts for a few, as in Shortcuts.
        let times = command == .volumeUp || command == .volumeDown ? 3 : 1
        await runFromWidget(.press(command, times: times), deviceID: tvID)
    }

    func openFromWidget(_ app: OrbitSnapshot.App, tvID: String) async {
        await runFromWidget(.open(TVApp(id: app.id, name: app.name)), deviceID: tvID)
    }

    /// A widget can't show an alert, so it shows a word or two instead.
    private func runFromWidget(_ action: TVShortcutAction, deviceID: String? = nil) async {
        let store = OrbitSharedStore()
        var problem: OrbitSharedStore.Problem?
        do {
            try await runShortcut(action, deviceID: deviceID, lifetime: Self.companionLifetime)
        } catch {
            problem = OrbitSharedStore.Problem(text: Self.widgetText(for: error), date: .now)
        }
        guard store.problem != nil || problem != nil else { return }
        store.problem = problem
        WidgetCenter.shared.reloadAllTimelines()
    }

    static func widgetText(for error: Error) -> String {
        switch error as? TVShortcutError {
        case .unreachable, .tvIsOff, nil: "No answer"
        case .noTV, .notPaired, .needsPro, .otherTVNeedsPro: "Open Orbit"
        case .unsupported, .refused: "Didn’t work"
        }
    }

    func answer(_ request: WatchRequest) async -> WatchReply {
        do {
            switch request {
            case .refresh:
                await purchases.refreshEntitlements()
                if deviceStore.selectedDevice == nil { throw TVShortcutError.noTV }
            case .press(let button, let tvID):
                guard let command = RemoteCommand(rawValue: button) else { throw TVShortcutError.unsupported("Your TV") }
                // Never on whichever TV happens to be chosen by now.
                guard let tvID else { throw TVShortcutError.noTV }
                try await runShortcut(.press(command, times: 1), deviceID: tvID, lifetime: Self.companionLifetime)
            case .open(let app, let tvID):
                try await runShortcut(.open(TVApp(id: app.id, name: app.name)), deviceID: tvID, lifetime: Self.companionLifetime)
            }
            var reply = WatchReply(snapshot: companionSnapshot)
            // Right after a press the TV may still report what was before it.
            if request == .refresh, let playback = liveTVState.playback { reply.isPlaying = playback == .playing }
            return reply
        } catch {
            return Self.watchReply(for: error, snapshot: companionSnapshot)
        }
    }

    static func watchReply(for error: Error, snapshot: OrbitSnapshot) -> WatchReply {
        switch error as? TVShortcutError {
        case .noTV: WatchReply(snapshot: snapshot, problem: .noTV)
        case .unreachable, .tvIsOff, nil: WatchReply(snapshot: snapshot, problem: .noAnswer)
        case .some(let error): WatchReply(snapshot: snapshot, problem: .other, message: error.text)
        }
    }
}

@MainActor
final class OrbitCompanions: NSObject {
    static let shared = OrbitCompanions()

    private weak var model: AppModel?
    private var sentToWatch: OrbitSnapshot?
    private let desk = WatchDesk()

    /// Runs at every launch, with or without a screen: a press on the Watch
    /// starts Orbit in the background and is delivered once this is ready.
    func start(_ model: AppModel) {
        guard self.model == nil else { return }
        self.model = model
        if WCSession.isSupported() {
            WCSession.default.delegate = self
            WCSession.default.activate()
        }
        observe()
    }

    /// Publishes again whenever something the snapshot reads has changed.
    private func observe() {
        guard let model else { return }
        let (snapshot, isKnown) = withObservationTracking {
            (model.companionSnapshot, model.purchases.entitlementsResolved)
        } onChange: { [weak self] in
            Task { @MainActor in self?.observe() }
        }
        // Until the purchase is checked, a Pro owner would look like Free.
        if isKnown { publish(snapshot) }
    }

    private func publish(_ snapshot: OrbitSnapshot) {
        let store = OrbitSharedStore()
        if store.snapshot != snapshot {
            store.snapshot = snapshot
            store.problem = nil
            WidgetCenter.shared.reloadAllTimelines()
            if #available(iOS 18.0, *) { ControlCenter.shared.reloadAllControls() }
        }
        sendToWatch(snapshot)
    }

    private func sendToWatch(_ snapshot: OrbitSnapshot) {
        guard WCSession.isSupported(), sentToWatch != snapshot else { return }
        let session = WCSession.default
        guard session.activationState == .activated, session.isWatchAppInstalled else { return }
        do {
            try session.updateApplicationContext([
                WatchWire.snapshotKey: WatchWire.encode(snapshot), WatchWire.madeAtKey: Date.now
            ])
            sentToWatch = snapshot
        } catch {
            // The Watch also asks for this each time it opens.
        }
    }

    private func watchChanged() {
        sentToWatch = nil
        guard let model, model.purchases.entitlementsResolved else { return }
        sendToWatch(model.companionSnapshot)
    }

    private func answer(_ data: Data) async -> Data {
        guard let model, let envelope = WatchWire.decode(WatchEnvelope.self, from: data) else { return Data() }
        let reply = await desk.answer(envelope) { await model.answer($0) }
        return WatchWire.encode(reply ?? WatchReply(snapshot: model.companionSnapshot, problem: .noAnswer))
    }
}

/// WatchConnectivity's reply can be called from anywhere, but isn't marked so.
private struct WatchReplyHandler: @unchecked Sendable {
    let send: (Data) -> Void
}

extension OrbitCompanions: WCSessionDelegate {
    nonisolated func session(
        _ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?
    ) {
        Task { @MainActor in self.watchChanged() }
    }

    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor in self.watchChanged() }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    /// The user switched to another Watch.
    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }

    nonisolated func session(
        _ session: WCSession, didReceiveMessageData messageData: Data,
        replyHandler: @escaping (Data) -> Void
    ) {
        let reply = WatchReplyHandler(send: replyHandler)
        Task { @MainActor in reply.send(await self.answer(messageData)) }
    }
}

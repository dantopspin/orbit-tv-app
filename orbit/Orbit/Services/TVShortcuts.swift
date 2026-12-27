import AppIntents
import Foundation
import UIKit

// What Siri, the Shortcuts app and the Action button can do with a saved TV.
// This runs in the app's own process, usually without its screen, and shares
// no pairing data. The widgets and the Watch app come through here too.

/// Why a shortcut couldn't do its job, in words Siri can say.
enum TVShortcutError: Error, Equatable, CustomLocalizedStringResourceConvertible {
    case noTV
    case needsPro(String)
    case otherTVNeedsPro
    case notPaired(String)
    case tvIsOff(String)
    case unreachable(String)
    case unsupported(String)
    case refused(String)

    var text: String {
        switch self {
        case .noTV: "Open Orbit and add a TV first."
        case .needsPro(let action): "\(action) is part of Orbit Pro. Open Orbit to get it."
        case .otherTVNeedsPro: "Orbit Free controls one TV. Orbit Pro controls them all."
        case .notPaired(let tv): "Open Orbit and connect to \(tv) first."
        case .tvIsOff(let tv): "\(tv) is off."
        case .unreachable(let tv): "Orbit couldn’t reach \(tv). Check that it’s on and uses the same Wi-Fi."
        case .unsupported(let tv): "\(tv) can’t do that from Orbit."
        case .refused(let reason): reason
        }
    }

    var localizedStringResource: LocalizedStringResource { "\(text)" }
}

enum TVShortcutAction: Equatable {
    case press(RemoteCommand, times: Int)
    case open(TVApp)
    case select(TVInput)

    var isPower: Bool {
        if case .press(.power, _) = self { true } else { false }
    }

    var opensApp: Bool {
        if case .open = self { true } else { false }
    }

    /// Opening apps is Pro in the app, so it is here too.
    var proName: String? {
        if case .open = self { "Opening apps" } else { nil }
    }
}

/// Connects to a TV and does one thing. In the background it then stays
/// connected for a moment, so the next press from a Watch or widget is quick.
@MainActor
final class TVShortcutSession {
    /// Siri gives up after about 30 seconds.
    let timeout: TimeInterval
    /// Lets the last message leave the phone before the connection closes.
    let settle: TimeInterval
    let idleLimit: TimeInterval

    private struct Link {
        let device: TVDevice
        let adapter: TVControlling
        var info: TVConnectionInfo?
        var lastUsed = ContinuousClock.now
    }

    private var link: Link?
    private var idleTask: Task<Void, Never>?
    private var backgroundTime = UIBackgroundTaskIdentifier.invalid

    init(timeout: TimeInterval = 12, settle: TimeInterval = 0.2, idleLimit: TimeInterval = 8) {
        self.timeout = timeout
        self.settle = settle
        self.idleLimit = idleLimit
    }

    func run(
        _ action: TVShortcutAction, on device: TVDevice, latest: TimeInterval = .infinity,
        staysConnected: @MainActor () -> Bool = { false },
        makeAdapter: () -> TVControlling
    ) async throws {
        idleTask?.cancel()
        idleTask = nil
        let canReuse = link.map { $0.device == device && $0.lastUsed.duration(to: .now) < .seconds(idleLimit) } ?? false
        if !canReuse {
            await close()
            link = Link(device: device, adapter: makeAdapter())
        }

        do {
            try await attempt(action, latest: latest)
        } catch {
            // Closed by someone else: the TV was removed or needs Pro now.
            let wasTakenAway = link == nil
            await close()
            // The TV may have dropped the open connection. Power isn't tried
            // again: if the first press did arrive, a second would undo it.
            guard canReuse, !wasTakenAway, !action.isPower, !Task.isCancelled,
                  (error as? TVControlError)?.affectsConnectionState == true else {
                throw Self.explain(error, name: device.name)
            }
            link = Link(device: device, adapter: makeAdapter())
            do {
                try await attempt(action, latest: latest)
            } catch {
                await close()
                throw Self.explain(error, name: device.name)
            }
        }

        // After Power the TV is in another state, so the next press looks again.
        // Asked only now: Orbit may have been opened meanwhile, and then the
        // remote has its own connection.
        if staysConnected(), !action.isPower {
            link?.lastUsed = .now
            closeWhenIdle()
        } else {
            try? await Task.sleep(nanoseconds: UInt64(settle * 1_000_000_000))
            await close()
        }
    }

    /// Connected, but only in case another press follows.
    var isIdle: Bool { idleTask != nil }

    /// A forgotten TV keeps no connection.
    func close(for deviceID: String) async {
        if link?.device.id == deviceID { await close() }
    }

    func close() async {
        idleTask?.cancel()
        idleTask = nil
        let adapter = link?.adapter
        link = nil
        await adapter?.disconnect()
        if backgroundTime != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTime)
            backgroundTime = .invalid
        }
    }

    private func closeWhenIdle() {
        if backgroundTime == .invalid {
            backgroundTime = UIApplication.shared.beginBackgroundTask { [weak self] in
                MainActor.assumeIsolated { self?.stopKeepingAwake() }
            }
        }
        idleTask = Task { [weak self, idleLimit] in
            try? await Task.sleep(nanoseconds: UInt64(idleLimit * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self?.close()
        }
    }

    /// iOS wants its time back now; it suspends apps that don't answer.
    private func stopKeepingAwake() {
        let task = backgroundTime
        backgroundTime = .invalid
        Task { await close() }
        UIApplication.shared.endBackgroundTask(task)
    }

    private func attempt(_ action: TVShortcutAction, latest: TimeInterval) async throws {
        let work = Task { @MainActor in try await perform(action, latest: latest) }
        let limit = Task {
            try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            work.cancel()
        }
        defer { limit.cancel() }
        try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }

    private func perform(_ action: TVShortcutAction, latest: TimeInterval) async throws {
        guard let link else { throw TVControlError.unreachable }
        let adapter = link.adapter
        let name = link.device.name
        let info: TVConnectionInfo
        if let known = link.info {
            info = known
        } else {
            info = try await adapter.connect()
        }
        try checkStillOpen(adapter)
        guard case .none = info.pairingRequirement else { throw TVShortcutError.notPaired(name) }
        guard info.state != .off || action.isPower else { throw TVShortcutError.tvIsOff(name) }
        self.link?.info = info
        // Connecting took so long that the press would surprise everyone.
        guard ProcessInfo.processInfo.systemUptime < latest else { throw TVControlError.unreachable }

        switch action {
        case .press(let command, let times):
            // A second Power press would undo the first.
            let count = action.isPower ? 1 : min(max(times, 1), 20)
            for index in 0..<count {
                if index > 0 { try await Task.sleep(nanoseconds: 120_000_000) }
                try checkStillOpen(adapter)
                try await adapter.send(command)
            }
        case .open(let app):
            guard info.capabilities.contains(.appLaunching) else { throw TVShortcutError.unsupported(name) }
            try await adapter.launch(app: app)
            try await adapter.confirmLaunch()
        case .select(let input):
            guard info.capabilities.contains(.inputSelection) else { throw TVShortcutError.unsupported(name) }
            try await adapter.select(input: input)
        }
    }

    /// Some TVs take a press without an open connection, so a closed one has
    /// to stop it here.
    private func checkStillOpen(_ adapter: TVControlling) throws {
        guard link?.adapter === adapter else { throw TVControlError.unreachable }
    }

    static func explain(_ error: Error, name: String) -> TVShortcutError {
        if let error = error as? TVShortcutError { return error }
        if let error = error as? TVControlError { return explain(error, name: name) }
        return .unreachable(name)
    }

    static func explain(_ error: TVControlError, name: String) -> TVShortcutError {
        switch error {
        case .permissionDenied: .notPaired(name)
        case .unsupported: .unsupported(name)
        case .rejected(_, let message): .refused(message ?? "\(name) didn’t accept that.")
        case .unreachable, .transport, .otherDevice, .invalidResponse: .unreachable(name)
        }
    }
}

/// The apps and inputs each TV last showed in Orbit, so they can be picked in
/// Shortcuts while the TV is off.
enum TVShortcutTargets {
    static let key = "orbit.shortcutTargets"

    static func all(defaults: UserDefaults = .standard) -> [String: [RemoteFavorite]] {
        guard let data = defaults.data(forKey: key),
              let saved = try? JSONDecoder().decode([String: [RemoteFavorite]].self, from: data) else { return [:] }
        return saved
    }

    static func remember(
        _ targets: [RemoteFavorite], kind: RemoteFavoriteKind, for deviceID: String,
        defaults: UserDefaults = .standard
    ) {
        guard !targets.isEmpty else { return }
        var saved = all(defaults: defaults)
        let updated = (saved[deviceID] ?? []).filter { $0.kind != kind } + targets
        guard saved[deviceID] != updated else { return }
        saved[deviceID] = updated
        guard let data = try? JSONEncoder().encode(saved) else { return }
        defaults.set(data, forKey: key)
        OrbitShortcuts.updateAppShortcutParameters()
    }
}

// MARK: Things to pick in Shortcuts

struct SavedTVEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "TV"
    static let defaultQuery = SavedTVQuery()

    let id: String
    let name: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct SavedTVQuery: EntityQuery {
    @MainActor
    func entities(for identifiers: [String]) async throws -> [SavedTVEntity] {
        try await suggestedEntities().filter { identifiers.contains($0.id) }
    }

    @MainActor
    func suggestedEntities() async throws -> [SavedTVEntity] {
        AppModel.shared.deviceStore.availableDevices.map { SavedTVEntity(id: $0.id, name: $0.shortcutName) }
    }
}

/// An app or input together with the TV it belongs to.
struct TVTargetID: Equatable {
    let deviceID: String
    let targetID: String

    init(deviceID: String, targetID: String) {
        self.deviceID = deviceID
        self.targetID = targetID
    }

    init?(_ text: String) {
        guard let data = text.data(using: .utf8),
              let parts = try? JSONDecoder().decode([String].self, from: data), parts.count == 2 else { return nil }
        self.init(deviceID: parts[0], targetID: parts[1])
    }

    var text: String {
        (try? JSONEncoder().encode([deviceID, targetID])).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }
}

struct TVAppEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "TV App"
    static let defaultQuery = TVAppQuery()

    let id: String
    let name: String
    let tvName: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(tvName)")
    }
}

struct TVAppQuery: EntityQuery {
    @MainActor
    func entities(for identifiers: [String]) async throws -> [TVAppEntity] {
        try await suggestedEntities().filter { identifiers.contains($0.id) }
    }

    @MainActor
    func suggestedEntities() async throws -> [TVAppEntity] {
        AppModel.shared.shortcutTargets(.app).map { TVAppEntity(id: $0.id, name: $0.name, tvName: $0.tv) }
    }
}

struct TVInputEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "TV Input"
    static let defaultQuery = TVInputQuery()

    let id: String
    let name: String
    let tvName: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(tvName)")
    }
}

struct TVInputQuery: EntityQuery {
    @MainActor
    func entities(for identifiers: [String]) async throws -> [TVInputEntity] {
        try await suggestedEntities().filter { identifiers.contains($0.id) }
    }

    @MainActor
    func suggestedEntities() async throws -> [TVInputEntity] {
        AppModel.shared.shortcutTargets(.input).map { TVInputEntity(id: $0.id, name: $0.name, tvName: $0.tv) }
    }
}

enum TVButton: String, AppEnum {
    case power, up, down, left, right, select, back, home
    case volumeUp, volumeDown, mute, play, pause, rewind, fastForward, channelUp, channelDown
    case menu, guide, info
    case digit0, digit1, digit2, digit3, digit4, digit5, digit6, digit7, digit8, digit9

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "TV Button"
    static let caseDisplayRepresentations: [TVButton: DisplayRepresentation] = [
        .power: "Power", .up: "Up", .down: "Down", .left: "Left", .right: "Right", .select: "OK",
        .back: "Back", .home: "Home", .volumeUp: "Volume Up", .volumeDown: "Volume Down",
        .mute: "Mute", .play: "Play", .pause: "Pause", .rewind: "Rewind",
        .fastForward: "Fast Forward", .channelUp: "Channel Up", .channelDown: "Channel Down",
        .menu: "Menu", .guide: "Guide", .info: "Info",
        .digit0: "0", .digit1: "1", .digit2: "2", .digit3: "3", .digit4: "4",
        .digit5: "5", .digit6: "6", .digit7: "7", .digit8: "8", .digit9: "9"
    ]

    var command: RemoteCommand? { RemoteCommand(rawValue: rawValue) }
}

// MARK: Actions

struct PressTVButtonIntent: AppIntent {
    static let title: LocalizedStringResource = "Press TV Button"
    static let description = IntentDescription("Presses a remote button on your TV.")

    @Parameter(title: "Button") var button: TVButton
    @Parameter(title: "Times", default: 1, inclusiveRange: (1, 20)) var times: Int
    @Parameter(title: "TV", description: "Leave empty for the TV you last used.") var tv: SavedTVEntity?

    static var parameterSummary: some ParameterSummary {
        Summary("Press \(\.$button) \(\.$times) times") { \.$tv }
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let command = button.command else { throw TVShortcutError.unsupported("Your TV") }
        try await AppModel.shared.runShortcut(.press(command, times: times), deviceID: tv?.id)
        return .result()
    }
}

struct OpenTVAppIntent: AppIntent {
    static let title: LocalizedStringResource = "Open TV App"
    static let description = IntentDescription(
        "Opens an app on your TV. Open Apps in Orbit once to fill the list. Needs Orbit Pro."
    )

    @Parameter(title: "App") var app: TVAppEntity

    static var parameterSummary: some ParameterSummary { Summary("Open \(\.$app) on TV") }

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let target = TVTargetID(app.id) else { throw TVShortcutError.noTV }
        try await AppModel.shared.runShortcut(
            .open(TVApp(id: target.targetID, name: app.name)), deviceID: target.deviceID
        )
        return .result()
    }
}

struct SelectTVInputIntent: AppIntent {
    static let title: LocalizedStringResource = "Switch TV Input"
    static let description = IntentDescription(
        "Switches your TV to another input. Open Input in Orbit once to fill the list."
    )

    @Parameter(title: "Input") var input: TVInputEntity

    static var parameterSummary: some ParameterSummary { Summary("Switch TV to \(\.$input)") }

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let target = TVTargetID(input.id) else { throw TVShortcutError.noTV }
        try await AppModel.shared.runShortcut(
            .select(TVInput(id: target.targetID, name: input.name)), deviceID: target.deviceID
        )
        return .result()
    }
}

// One-tap actions for the TV used last. Each is its own type, so it can sit
// on the Action button without any setup.

struct MuteTVIntent: AppIntent {
    static let title: LocalizedStringResource = "Mute TV"
    static let description = IntentDescription("Mutes your TV, or turns its sound back on.")

    @MainActor
    func perform() async throws -> some IntentResult {
        try await AppModel.shared.runShortcut(.press(.mute, times: 1))
        return .result()
    }
}

struct PauseTVIntent: AppIntent {
    static let title: LocalizedStringResource = "Pause TV"
    static let description = IntentDescription("Pauses what’s playing on your TV.")

    @MainActor
    func perform() async throws -> some IntentResult {
        try await AppModel.shared.runShortcut(.press(.pause, times: 1))
        return .result()
    }
}

struct PlayTVIntent: AppIntent {
    static let title: LocalizedStringResource = "Play TV"
    static let description = IntentDescription("Continues what’s paused on your TV.")

    @MainActor
    func perform() async throws -> some IntentResult {
        try await AppModel.shared.runShortcut(.press(.play, times: 1))
        return .result()
    }
}

struct TVVolumeUpIntent: AppIntent {
    static let title: LocalizedStringResource = "TV Volume Up"
    static let description = IntentDescription("Turns your TV up a little.")

    @MainActor
    func perform() async throws -> some IntentResult {
        try await AppModel.shared.runShortcut(.press(.volumeUp, times: 3))
        return .result()
    }
}

struct TVVolumeDownIntent: AppIntent {
    static let title: LocalizedStringResource = "TV Volume Down"
    static let description = IntentDescription("Turns your TV down a little.")

    @MainActor
    func perform() async throws -> some IntentResult {
        try await AppModel.shared.runShortcut(.press(.volumeDown, times: 3))
        return .result()
    }
}

struct TVPowerIntent: AppIntent {
    static let title: LocalizedStringResource = "TV Power"
    static let description = IntentDescription(
        "Presses your TV’s power button. Many TVs can only be turned off this way."
    )

    @MainActor
    func perform() async throws -> some IntentResult {
        try await AppModel.shared.runShortcut(.press(.power, times: 1))
        return .result()
    }
}

struct OrbitShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: MuteTVIntent(),
            phrases: ["Mute the TV with \(.applicationName)", "Mute my TV in \(.applicationName)"],
            shortTitle: "Mute", systemImageName: "speaker.slash"
        )
        AppShortcut(
            intent: PauseTVIntent(),
            phrases: ["Pause the TV with \(.applicationName)", "Pause my TV in \(.applicationName)"],
            shortTitle: "Pause", systemImageName: "pause"
        )
        AppShortcut(
            intent: PlayTVIntent(),
            phrases: ["Play the TV with \(.applicationName)", "Continue my TV in \(.applicationName)"],
            shortTitle: "Play", systemImageName: "play"
        )
        AppShortcut(
            intent: TVVolumeUpIntent(),
            phrases: ["Turn up the TV with \(.applicationName)", "TV volume up in \(.applicationName)"],
            shortTitle: "Volume Up", systemImageName: "speaker.plus"
        )
        AppShortcut(
            intent: TVVolumeDownIntent(),
            phrases: ["Turn down the TV with \(.applicationName)", "TV volume down in \(.applicationName)"],
            shortTitle: "Volume Down", systemImageName: "speaker.minus"
        )
        AppShortcut(
            intent: TVPowerIntent(),
            phrases: ["Turn off the TV with \(.applicationName)", "TV power in \(.applicationName)"],
            shortTitle: "Power", systemImageName: "power"
        )
        AppShortcut(
            intent: OpenTVAppIntent(),
            phrases: ["Open \(\.$app) with \(.applicationName)", "Open a TV app with \(.applicationName)"],
            shortTitle: "Open App", systemImageName: "square.grid.2x2"
        )
    }
}

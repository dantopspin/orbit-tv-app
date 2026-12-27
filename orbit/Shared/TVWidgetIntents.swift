import AppIntents

// What a widget or Control Center button does. An AudioPlaybackIntent runs in
// the iPhone app, not in the widget, so widgets never need a pairing key.

struct TVWidgetPressIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Press TV Button"
    static let isDiscoverable = false

    /// A `RemoteCommand` raw value.
    @Parameter(title: "Button") var button: String
    /// The TV the widget or Control Center button was made for. Without one,
    /// such as before a TV is set up, the current TV counts.
    @Parameter(title: "TV") var tvID: String?

    init() {}
    init(_ button: String, tvID: String? = nil) {
        self.button = button
        self.tvID = tvID
    }

    func perform() async throws -> some IntentResult {
        #if !ORBIT_WIDGETS
        await AppModel.shared.pressFromWidget(button, tvID: tvID)
        #endif
        return .result()
    }
}

struct TVWidgetOpenAppIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Open TV App"
    static let isDiscoverable = false

    @Parameter(title: "App") var appID: String
    @Parameter(title: "Name") var name: String
    @Parameter(title: "TV") var tvID: String

    init() {}
    init(_ app: OrbitSnapshot.App, tvID: String) {
        appID = app.id
        name = app.name
        self.tvID = tvID
    }

    func perform() async throws -> some IntentResult {
        #if !ORBIT_WIDGETS
        await AppModel.shared.openFromWidget(OrbitSnapshot.App(id: appID, name: name), tvID: tvID)
        #endif
        return .result()
    }
}

struct OpenOrbitIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Orbit"
    static let isDiscoverable = false
    static let openAppWhenRun = true

    func perform() async throws -> some IntentResult { .result() }
}

import SwiftUI
import WidgetKit

@main
struct OrbitWidgetBundle: WidgetBundle {
    var body: some Widget {
        RemoteWidget()
        PowerWidget()
        MuteWidget()
        VolumeWidget()
        if #available(iOS 18.0, *) {
            OrbitControls().body
        }
    }
}

// MARK: Data

struct RemoteEntry: TimelineEntry {
    let date: Date
    var snapshot: OrbitSnapshot
    var problem: String?

    static let sample = RemoteEntry(
        date: .now,
        snapshot: OrbitSnapshot(tvID: "sample", tvName: "Living Room")
    )
}

struct RemoteProvider: TimelineProvider {
    func placeholder(in context: Context) -> RemoteEntry { .sample }

    func getSnapshot(in context: Context, completion: @escaping (RemoteEntry) -> Void) {
        let entry = RemoteEntry(date: .now, snapshot: OrbitSharedStore().snapshot)
        completion(context.isPreview && entry.snapshot.tvID == nil ? .sample : entry)
    }

    /// The app asks for a new timeline when something changes, so this one
    /// only has to take a problem off the widget again.
    func getTimeline(in context: Context, completion: @escaping (Timeline<RemoteEntry>) -> Void) {
        let store = OrbitSharedStore()
        let now = Date.now
        var entries = [RemoteEntry(date: now, snapshot: store.snapshot)]
        if let problem = store.problem {
            let end = problem.date.addingTimeInterval(OrbitSharedStore.problemDuration)
            if end > now {
                entries = [
                    RemoteEntry(date: now, snapshot: store.snapshot, problem: problem.text),
                    RemoteEntry(date: end, snapshot: store.snapshot)
                ]
            }
        }
        completion(Timeline(entries: entries, policy: .never))
    }
}

// MARK: Home Screen

struct RemoteWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "OrbitRemote", provider: RemoteProvider()) { entry in
            RemoteWidgetView(entry: entry)
                .containerBackground(Color(uiColor: .systemGroupedBackground), for: .widget)
        }
        .configurationDisplayName("TV Remote")
        .description("Power, mute and volume. The larger one adds your favorite apps with Orbit Pro.")
        .supportedFamilies([.systemSmall, .systemMedium])
        .contentMarginsDisabled()
    }
}

struct RemoteWidgetView: View {
    let entry: RemoteEntry

    @Environment(\.widgetFamily) private var family

    var body: some View {
        if entry.snapshot.tvID == nil {
            SetUpView()
        } else {
            VStack(spacing: 8) {
                TVNameLabel(entry: entry)
                    .font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if family == .systemSmall {
                    HStack(spacing: 8) { power; mute }
                    HStack(spacing: 8) { volumeDown; volumeUp }
                } else {
                    HStack(spacing: 8) { power; mute; volumeDown; volumeUp }
                    HStack(spacing: 8) { secondRow }
                }
            }
            .padding(12)
        }
    }

    private var power: some View { WidgetKey(entry: entry, button: "power", symbol: "power", label: "Power", isPower: true) }
    private var mute: some View { WidgetKey(entry: entry, button: "mute", symbol: "speaker.slash", label: "Mute") }
    private var volumeDown: some View { WidgetKey(entry: entry, button: "volumeDown", symbol: "minus", label: "Volume down") }
    private var volumeUp: some View { WidgetKey(entry: entry, button: "volumeUp", symbol: "plus", label: "Volume up") }

    /// Favorite apps with Pro. Without any, four more buttons.
    @ViewBuilder
    private var secondRow: some View {
        let apps = Array(entry.snapshot.favoriteApps.prefix(3))
        if apps.isEmpty {
            WidgetKey(entry: entry, button: "back", symbol: "arrow.uturn.backward", label: "Back")
            WidgetKey(entry: entry, button: "home", symbol: "house", label: "Home")
            WidgetKey(entry: entry, button: "play", symbol: "play.fill", label: "Play")
            WidgetKey(entry: entry, button: "pause", symbol: "pause.fill", label: "Pause")
        } else {
            ForEach(apps) { app in
                Button(intent: TVWidgetOpenAppIntent(app, tvID: entry.snapshot.tvID ?? "")) {
                    Text(app.name)
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .padding(.horizontal, 8)
                        .modifier(KeyShape())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open \(app.name)")
            }
        }
    }
}

/// The TV's name, or what went wrong with the last press.
private struct TVNameLabel: View {
    let entry: RemoteEntry

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: entry.problem == nil ? "tv" : "exclamationmark.circle")
                .imageScale(.small)
                .accessibilityHidden(true)
            Text(entry.problem ?? entry.snapshot.tvName ?? "Orbit")
                .lineLimit(1)
        }
    }
}

private struct SetUpView: View {
    var body: some View {
        VStack(alignment: .leading) {
            Image(systemName: "tv")
                .font(.system(size: 18, weight: .medium))
                .frame(width: 44, height: 44)
                .background(Circle().fill(Color.primary.opacity(0.08)))
                .accessibilityHidden(true)
            Spacer(minLength: 8)
            Text("Set up your TV")
                .font(.system(size: 17, weight: .semibold))
            Text("Tap to open Orbit")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .padding(14)
    }
}

private struct WidgetKey: View {
    let entry: RemoteEntry
    let button: String
    let symbol: String
    let label: String
    var isPower = false

    var body: some View {
        let hasButton = entry.snapshot.has(button)

        Button(intent: TVWidgetPressIntent(button, tvID: entry.snapshot.tvID)) {
            Image(systemName: symbol)
                .font(.system(size: 19, weight: .semibold))
                .modifier(KeyShape(isPower: isPower && hasButton))
        }
        .buttonStyle(.plain)
        .disabled(!hasButton)
        .opacity(hasButton ? 1 : 0.35)
        .accessibilityLabel(label)
    }
}

private struct KeyShape: ViewModifier {
    var isPower = false

    @Environment(\.widgetRenderingMode) private var renderingMode

    func body(content: Content) -> some View {
        // A tinted Home Screen paints everything in one color, so a solid
        // key would swallow its own icon.
        let isFullColor = renderingMode == .fullColor
        let red = Color(red: 0.85, green: 0.18, blue: 0.15)

        content
            .foregroundStyle(isPower && isFullColor ? Color.white : .primary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Capsule().fill(isPower && isFullColor ? red : Color.primary.opacity(isPower ? 0.25 : 0.08)))
            .contentShape(Capsule())
    }
}

// MARK: Lock Screen

struct PowerWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "OrbitPower", provider: RemoteProvider()) { entry in
            LockKey(entry: entry, button: "power", symbol: "power", label: "TV power")
        }
        .configurationDisplayName("TV Power")
        .description("Presses your TV’s power button.")
        .supportedFamilies([.accessoryCircular])
    }
}

struct MuteWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "OrbitMute", provider: RemoteProvider()) { entry in
            LockKey(entry: entry, button: "mute", symbol: "speaker.slash", label: "Mute TV")
        }
        .configurationDisplayName("Mute TV")
        .description("Mutes your TV, or turns its sound back on.")
        .supportedFamilies([.accessoryCircular])
    }
}

private struct LockKey: View {
    let entry: RemoteEntry
    let button: String
    let symbol: String
    let label: String

    var body: some View {
        Group {
            // Without a TV there is nothing to press, so a tap opens Orbit.
            if entry.snapshot.tvID == nil {
                icon
            } else {
                let hasButton = entry.snapshot.has(button)
                Button(intent: TVWidgetPressIntent(button, tvID: entry.snapshot.tvID)) { icon }
                    .buttonStyle(.plain)
                    .disabled(!hasButton)
                    .opacity(hasButton ? 1 : 0.35)
            }
        }
        .accessibilityLabel(label)
        .containerBackground(.clear, for: .widget)
    }

    private var icon: some View {
        Image(systemName: entry.problem == nil ? symbol : "exclamationmark")
            .font(.system(size: 24, weight: .medium))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .lockKeyBackground(Circle())
    }
}

struct VolumeWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "OrbitVolume", provider: RemoteProvider()) { entry in
            VolumeWidgetView(entry: entry)
                .containerBackground(.clear, for: .widget)
        }
        .configurationDisplayName("TV Volume")
        .description("Turns your TV up or down.")
        .supportedFamilies([.accessoryRectangular])
    }
}

private struct VolumeWidgetView: View {
    let entry: RemoteEntry

    var body: some View {
        if entry.snapshot.tvID == nil {
            Label("Set up your TV", systemImage: "tv")
                .font(.headline)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                TVNameLabel(entry: entry)
                    .font(.system(size: 14, weight: .semibold))
                HStack(spacing: 8) {
                    key("volumeDown", "minus", "Volume down")
                    key("volumeUp", "plus", "Volume up")
                }
            }
        }
    }

    private func key(_ button: String, _ symbol: String, _ label: String) -> some View {
        Button(intent: TVWidgetPressIntent(button, tvID: entry.snapshot.tvID)) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .semibold))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .lockKeyBackground(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!entry.snapshot.has(button))
        .opacity(entry.snapshot.has(button) ? 1 : 0.35)
        .accessibilityLabel(label)
    }
}

private extension View {
    /// Not `AccessoryWidgetBackground`: inside a button it takes the touches,
    /// so iOS opens the app instead of pressing the button.
    func lockKeyBackground(_ shape: some Shape) -> some View {
        background(shape.fill(Color.primary.opacity(0.2)))
            .contentShape(shape)
    }
}

import SwiftUI
import WidgetKit

// Buttons for Control Center, the bottom of the Lock Screen and the Action button.

@available(iOS 18.0, *)
struct OrbitControls: WidgetBundle {
    var body: some Widget {
        OpenOrbitControl()
        PowerControl()
        MuteControl()
        VolumeUpControl()
        VolumeDownControl()
        PlayControl()
        PauseControl()
    }
}

@available(iOS 18.0, *)
struct OpenOrbitControl: ControlWidget {
    struct Provider: ControlValueProvider {
        let previewValue = "Living Room"
        func currentValue() async throws -> String { OrbitSharedStore().snapshot.tvName ?? "Set up your TV" }
    }

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "OrbitOpen", provider: Provider()) { tvName in
            ControlWidgetButton(action: OpenOrbitIntent()) {
                Label("Orbit", systemImage: "appletvremote.gen4")
                Text(tvName)
            }
        }
        .displayName("Open Orbit")
        .description("Opens the full remote.")
    }
}

@available(iOS 18.0, *)
struct PowerControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        tvControl("power", "TV Power", "power", "Presses your TV’s power button.")
    }
}

@available(iOS 18.0, *)
struct MuteControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        tvControl("mute", "Mute TV", "speaker.slash", "Mutes your TV, or turns its sound back on.")
    }
}

@available(iOS 18.0, *)
struct VolumeUpControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        tvControl("volumeUp", "TV Volume Up", "plus", "Turns your TV up a little.")
    }
}

@available(iOS 18.0, *)
struct VolumeDownControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        tvControl("volumeDown", "TV Volume Down", "minus", "Turns your TV down a little.")
    }
}

@available(iOS 18.0, *)
struct PlayControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        tvControl("play", "Play TV", "play.fill", "Continues what’s paused on your TV.")
    }
}

@available(iOS 18.0, *)
struct PauseControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        tvControl("pause", "Pause TV", "pause.fill", "Pauses what’s playing on your TV.")
    }
}

@available(iOS 18.0, *)
private struct CurrentTV: ControlValueProvider {
    let previewValue: String? = nil
    func currentValue() async throws -> String? { OrbitSharedStore().snapshot.tvID }
}

@available(iOS 18.0, *)
@MainActor
private func tvControl(
    _ button: String, _ title: LocalizedStringResource, _ symbol: String, _ description: LocalizedStringResource
) -> some ControlWidgetConfiguration {
    // Renewed whenever another TV is chosen, so a tap always names its TV.
    StaticControlConfiguration(kind: "Orbit.\(button)", provider: CurrentTV()) { tvID in
        ControlWidgetButton(action: TVWidgetPressIntent(button, tvID: tvID)) {
            Label(String(localized: title), systemImage: symbol)
        }
    }
    .displayName(title)
    .description(description)
}

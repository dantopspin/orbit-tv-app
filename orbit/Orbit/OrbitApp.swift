import SwiftUI
import UIKit

@main
struct OrbitApp: App {
    @State private var appModel = AppModel.shared
    @AppStorage(AppSettings.Keys.darkMode) private var darkMode = false

    init() {
        #if DEBUG
        if AppModel.isUnderTest { return }
        #endif
        _ = OrbitDiagnostics.shared
        OrbitCompanions.shared.start(AppModel.shared)
    }

    var body: some Scene {
        WindowGroup {
            #if DEBUG
            // Unit tests bring their own TVs. The app's screens would search
            // the real network next to them.
            if !AppModel.isUnderTest { root }
            #else
            root
            #endif
        }
    }

    private var root: some View {
        RootView()
            .environment(appModel)
            .background(WindowAppearance(style: darkMode ? .dark : .unspecified))
    }
}

/// Sets light or dark on the whole window. `preferredColorScheme(nil)` leaves
/// a sheet that is already open, such as Settings, stuck in dark.
private struct WindowAppearance: UIViewRepresentable {
    let style: UIUserInterfaceStyle

    func makeUIView(context: Context) -> StyleView {
        let view = StyleView()
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        return view
    }

    func updateUIView(_ view: StyleView, context: Context) {
        view.style = style
    }

    final class StyleView: UIView {
        var style: UIUserInterfaceStyle = .unspecified {
            didSet { window?.overrideUserInterfaceStyle = style }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            window?.overrideUserInterfaceStyle = style
        }
    }
}

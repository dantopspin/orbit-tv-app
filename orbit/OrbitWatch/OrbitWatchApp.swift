import SwiftUI

@main
struct OrbitWatchApp: App {
    @State private var remote = WatchRemote()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            WatchRootView()
                .environment(remote)
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active { remote.refresh() }
        }
    }
}

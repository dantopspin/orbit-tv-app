import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(AppSettings.Keys.onboardingCompleted) private var onboardingCompleted = false
    @AppStorage(AppSettings.Keys.tvSetupDeferred) private var tvSetupDeferred = true

    var body: some View {
        Group {
            if !onboardingCompleted {
                OnboardingFlowView()
            } else if appModel.currentDevice == nil {
                if tvSetupDeferred {
                    NoTVHomeView()
                } else {
                    DiscoveryView()
                }
            } else {
                RemoteView()
            }
        }
        .background(Color.orbitBackground.ignoresSafeArea())
        .task {
            if onboardingCompleted, appModel.currentDevice != nil {
                appModel.connect()
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            guard onboardingCompleted else { return }

            switch newPhase {
            case .active:
                appModel.appDidBecomeActive()
            case .background:
                appModel.appDidEnterBackground()
            case .inactive:
                appModel.releaseAllNativeHolds()
            @unknown default:
                break
            }
        }
    }
}

/// Shown while there is no TV and setup was put off with Later.
struct NoTVHomeView: View {
    @State private var showDiscovery = false
    @State private var showSettings = false

    var body: some View {
        NavigationStack {
            OrbitScreen {
                OrbitHero(
                    title: "No TV Yet",
                    message: "Set it up when you’re near your TV."
                )

                OrbitFactList {
                    OrbitFact(
                        symbol: .icon("tv"),
                        title: "Works with",
                        detail: "Samsung, LG, Google TV, Android TV"
                    )
                    OrbitFact(
                        symbol: .icon("wifi"),
                        title: "Same Wi-Fi",
                        detail: "For both your iPhone and your TV"
                    )
                }
            } footer: {
                Button("Set Up My TV") {
                    showDiscovery = true
                }
                .buttonStyle(OrbitPrimaryButtonStyle())
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                OrbitBarItem(placement: .topBarTrailing) {
                    showSettings = true
                } label: {
                    Image(systemName: "gearshape")
                        .accessibilityLabel("Settings")
                }
            }
            .sheet(isPresented: $showDiscovery) {
                DiscoveryView(showsCloseButton: true)
            }
            .sheet(isPresented: $showSettings) {
                SettingsView()
            }
        }
    }
}

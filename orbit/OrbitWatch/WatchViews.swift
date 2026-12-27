import SwiftUI
import WatchKit

struct WatchRootView: View {
    @Environment(WatchRemote.self) private var remote
    @State private var page = 0

    var body: some View {
        if let problem = remote.problem {
            WatchProblemView(problem: problem)
        } else if remote.isWaitingForPhone {
            ProgressView("Asking iPhone…")
        } else {
            NavigationStack {
                TabView(selection: $page) {
                    ArrowsPage().tag(0)
                    ControlsPage().tag(1)
                    if !remote.snapshot.favoriteApps.isEmpty {
                        AppsPage().tag(2)
                    }
                }
                .tabViewStyle(.verticalPage)
                .modifier(TVNameTitle())
            }
        }
    }
}

extension Color {
    fileprivate static let key = Color(white: 0.12)
}

private enum WatchLayout {
    /// Keeps keys clear of the page dots and the edge.
    static let side: CGFloat = 10
    /// The lowest row sits where the corners already curve in.
    static let cornerSide: CGFloat = 24
    static let bottom: CGFloat = 14
    /// 40 and 41 mm Watches, where a message and its button barely fit.
    @MainActor
    static var isSmall: Bool { WKInterfaceDevice.current().screenBounds.width < 180 }
}

/// The TV's name across from the clock.
private struct TVNameTitle: ViewModifier {
    @Environment(WatchRemote.self) private var remote

    func body(content: Content) -> some View {
        content.toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Text(remote.snapshot.tvName ?? "Orbit")
                    .font(.headline)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    // Stops before the clock.
                    .frame(width: WKInterfaceDevice.current().screenBounds.width * 0.6, alignment: .leading)
                    .accessibilityRemoveTraits(.isButton)
                    .accessibilityAddTraits(.isHeader)
            }
        }
    }
}

/// A pressed key gets lighter at once and fades back.
private struct WatchKeyStyle<S: Shape>: ButtonStyle {
    let shape: S
    var fill = Color.key

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(shape.fill(fill))
            .overlay(shape.fill(Color.white.opacity(configuration.isPressed ? 0.18 : 0)))
            .contentShape(shape)
    }
}

private extension View {
    /// Fades a button this TV doesn't have. Others keep their place.
    func available(_ isAvailable: Bool) -> some View {
        disabled(!isAvailable).opacity(isAvailable ? 1 : 0.35)
    }
}

// MARK: Arrows

private struct ArrowsPage: View {
    @Environment(WatchRemote.self) private var remote

    var body: some View {
        GeometryReader { proxy in
            let key = min(42, proxy.size.width * 0.22)
            let ring = min(proxy.size.width * 0.72, proxy.size.height - key - 6 - WatchLayout.bottom)

            VStack(spacing: 6) {
                Ring(size: ring)
                    .frame(maxWidth: .infinity)

                HStack {
                    small("arrow.uturn.backward", "Back", key) { remote.press("back") }
                    Spacer()
                    small("playpause.fill", "Play or pause", key) { remote.playPause() }
                        .available(remote.snapshot.has("play"))
                    Spacer()
                    small("house", "Home", key) { remote.press("home") }
                }
                .padding(.horizontal, WatchLayout.cornerSide)
            }
            .padding(.bottom, WatchLayout.bottom)
            .frame(maxHeight: .infinity, alignment: .bottom)
        }
        .ignoresSafeArea(edges: .bottom)
    }

    private func small(
        _ symbol: String, _ label: String, _ size: CGFloat, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.4, weight: .semibold))
                .frame(width: size, height: size)
        }
        .buttonStyle(WatchKeyStyle(shape: Circle()))
        .accessibilityLabel(label)
    }
}

private struct Ring: View {
    let size: CGFloat

    @Environment(WatchRemote.self) private var remote

    var body: some View {
        let ok = size * 0.4

        ZStack {
            Circle().fill(Color.key)
            arrow("up", "chevron.up", "Up", from: 225)
            arrow("right", "chevron.right", "Right", from: 315)
            arrow("down", "chevron.down", "Down", from: 45)
            arrow("left", "chevron.left", "Left", from: 135)

            Button { remote.press("select") } label: {
                Text("OK")
                    .font(.system(size: ok * 0.3, weight: .bold))
                    .foregroundStyle(.black)
                    .frame(width: ok, height: ok)
            }
            .buttonStyle(WatchKeyStyle(shape: Circle(), fill: .white))
        }
        .frame(width: size, height: size)
    }

    /// Each arrow owns a quarter of the ring, so a tap needn't be exact.
    private func arrow(_ button: String, _ symbol: String, _ label: String, from start: Double) -> some View {
        let middle = (start + 45) * .pi / 180

        return Button { remote.press(button) } label: {
            Image(systemName: symbol)
                .font(.system(size: size * 0.12, weight: .bold))
                .offset(x: cos(middle) * size * 0.35, y: sin(middle) * size * 0.35)
                .frame(width: size, height: size)
        }
        .buttonStyle(WatchKeyStyle(shape: RingQuarter(start: start), fill: .clear))
        .accessibilityLabel(label)
    }
}

private struct RingQuarter: Shape {
    let start: Double

    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let radius = min(rect.width, rect.height) / 2
        return Path { path in
            path.addArc(
                center: center, radius: radius,
                startAngle: .degrees(start), endAngle: .degrees(start + 90), clockwise: false
            )
            path.addArc(
                center: center, radius: radius * 0.4,
                startAngle: .degrees(start + 90), endAngle: .degrees(start), clockwise: true
            )
            path.closeSubpath()
        }
    }
}

// MARK: Volume and playback

private struct ControlsPage: View {
    @Environment(WatchRemote.self) private var remote

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                key("minus", "Volume down") { remote.press("volumeDown") }
                    .available(remote.snapshot.has("volumeDown"))
                key("speaker.slash", "Mute") { remote.press("mute") }
                    .available(remote.snapshot.has("mute"))
                key("plus", "Volume up") { remote.press("volumeUp") }
                    .available(remote.snapshot.has("volumeUp"))
            }
            HStack(spacing: 8) {
                key("backward.fill", "Rewind") { remote.press("rewind") }
                key("playpause.fill", "Play or pause") { remote.playPause() }
                key("forward.fill", "Fast forward") { remote.press("fastForward") }
            }
            .available(remote.snapshot.has("play"))
            Button { remote.press("power") } label: {
                Label("Power", systemImage: "power")
                    .font(.system(size: 17, weight: .semibold))
                    .frame(maxWidth: .infinity, maxHeight: 54)
            }
            .buttonStyle(WatchKeyStyle(shape: Capsule(), fill: Color(red: 0.85, green: 0.18, blue: 0.15)))
            .available(remote.snapshot.has("power"))
        }
        .padding(.horizontal, WatchLayout.side)
    }

    private func key(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .semibold))
                .frame(maxWidth: .infinity, maxHeight: 54)
        }
        .buttonStyle(WatchKeyStyle(shape: Capsule()))
        .accessibilityLabel(label)
    }
}

// MARK: Apps

private struct AppsPage: View {
    @Environment(WatchRemote.self) private var remote

    var body: some View {
        ScrollView {
            VStack(spacing: 6) {
                ForEach(remote.snapshot.favoriteApps) { app in
                    Button { remote.open(app) } label: {
                        Text(app.name)
                            .font(.body.weight(.semibold))
                            .lineLimit(1)
                            .padding(.horizontal, 16)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }
                    .buttonStyle(WatchKeyStyle(shape: Capsule()))
                    .accessibilityLabel("Open \(app.name)")
                }
            }
            .padding(.horizontal, WatchLayout.side)
        }
    }
}

// MARK: Problems

private struct WatchProblemView: View {
    let problem: WatchRemote.Problem

    @Environment(WatchRemote.self) private var remote

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 2) {
                    Image(systemName: symbol)
                        .font(.system(size: WatchLayout.isSmall ? 14 : 20, weight: .medium))
                        .frame(width: WatchLayout.isSmall ? 28 : 44, height: WatchLayout.isSmall ? 28 : 44)
                        .background(Circle().fill(Color.key))
                        .padding(.bottom, WatchLayout.isSmall ? 2 : 6)
                        .accessibilityHidden(true)
                    Text(title)
                        .font(.headline)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(.secondary)

                    if problem != .noTV {
                        Button { remote.tryAgain() } label: {
                            Text(remote.isRetrying ? "Trying…" : "Try Again")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(.black)
                                .frame(maxWidth: .infinity, minHeight: WatchLayout.isSmall ? 38 : 44)
                        }
                        .buttonStyle(WatchKeyStyle(shape: Capsule(), fill: .white))
                        .disabled(remote.isRetrying)
                        .padding(.top, WatchLayout.isSmall ? 6 : 10)
                    }
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, WatchLayout.side)
            }
            .modifier(TVNameTitle())
        }
    }

    private var symbol: String {
        switch problem {
        case .noPhone, .noTV: "iphone"
        case .noAnswer, .other: "tv"
        }
    }

    private var title: String {
        switch problem {
        case .noPhone: "iPhone Not Nearby"
        case .noTV: "Set Up on iPhone"
        case .noAnswer: "TV Didn’t Answer"
        case .other: "That Didn’t Work"
        }
    }

    private var message: String {
        switch problem {
        case .noPhone: "Orbit reaches your TV through your iPhone."
        case .noTV: "Open Orbit on your iPhone and choose your TV."
        case .noAnswer: "Check that it’s on, then try again."
        case .other(let text): text
        }
    }
}

import SwiftUI
import UIKit

/// Holds a key down on TVs that support it: which key, which touch, and
/// whether it went down or up.
typealias RemoteHold = (RemoteCommand, UUID, Bool) -> Void

struct DPadView: View {
    let onCommand: (RemoteCommand, Bool) -> Void
    var onHold: RemoteHold?

    var body: some View {
        GeometryReader { proxy in
            let size = min(proxy.size.width, proxy.size.height)
            let okSize = size * 0.385

            ZStack {
                Circle()
                    .fill(Color.orbitSurface)

                DirectionButton(command: .up, size: size, onCommand: onCommand, onHold: onHold)
                DirectionButton(command: .down, size: size, onCommand: onCommand, onHold: onHold)
                DirectionButton(command: .left, size: size, onCommand: onCommand, onHold: onHold)
                DirectionButton(command: .right, size: size, onCommand: onCommand, onHold: onHold)

                Circle()
                    .fill(Color.orbitBadge)
                    .frame(width: okSize + 20, height: okSize + 20)
                    // Touches on the ring belong to neither side.
                    .contentShape(Circle())
                    .onTapGesture {}
                    .accessibilityHidden(true)

                Button {
                    onCommand(.select, false)
                } label: {
                    Text("OK")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(Color(uiColor: .systemBackground))
                        .frame(width: okSize, height: okSize)
                        .background(Circle().fill(Color.primary))
                        .contentShape(Circle())
                }
                .buttonStyle(OrbitPressStyle(cornerRadius: okSize / 2))
                .accessibilityLabel("OK")
            }
            .frame(width: size, height: size)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .aspectRatio(1, contentMode: .fit)
    }
}

/// A quarter of the arrow pad. The whole quarter is the button.
private struct PadQuarter: Shape {
    let middle: Angle

    func path(in rect: CGRect) -> Path {
        Path { path in
            let center = CGPoint(x: rect.midX, y: rect.midY)
            path.move(to: center)
            path.addArc(
                center: center,
                radius: min(rect.width, rect.height) / 2,
                startAngle: middle - .degrees(45),
                endAngle: middle + .degrees(45),
                clockwise: false
            )
            path.closeSubpath()
        }
    }
}

private struct DirectionButton: View {
    let command: RemoteCommand
    let size: CGFloat
    let onCommand: (RemoteCommand, Bool) -> Void
    let onHold: RemoteHold?

    private var look: (name: String, icon: String, angle: Double, x: CGFloat, y: CGFloat) {
        switch command {
        case .up: return ("Up", "chevron.up", -90, 0, -1)
        case .down: return ("Down", "chevron.down", 90, 0, 1)
        case .left: return ("Left", "chevron.left", 180, -1, 0)
        default: return ("Right", "chevron.right", 0, 1, 0)
        }
    }

    var body: some View {
        let look = look
        let quarter = PadQuarter(middle: .degrees(look.angle))
        let reach = size * 0.35

        RepeatableRemoteButton(
            pressShape: AnyShape(quarter),
            action: { onCommand(command, $0) },
            hold: onHold.map { hold in { hold(command, $0, $1) } }
        ) {
            Image(systemName: look.icon)
                .font(.system(size: 22, weight: .semibold))
                .offset(x: look.x * reach, y: look.y * reach)
                .frame(width: size, height: size)
                .contentShape(quarter)
        }
        .foregroundStyle(.primary)
        .accessibilityLabel(look.name)
    }
}

/// An arrow or volume key. It sends on touch down, like a physical
/// remote. Held, it stays down on TVs that support that and repeats on
/// the others. At accessibility text sizes the screen scrolls, so a
/// single press sends on release instead.
struct RepeatableRemoteButton<Label: View>: View {
    let pressShape: AnyShape
    let action: (Bool) -> Void
    var hold: ((UUID, Bool) -> Void)?
    @ViewBuilder let label: () -> Label

    /// Sliding this far off a key lets go of it.
    private let slideLimit: CGFloat = 44

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scenePhase
    @GestureState private var isTouching = false
    @State private var touchHandled = false
    @State private var isPressed = false
    @State private var didRepeat = false
    @State private var repeatTask: Task<Void, Never>?
    /// Lets go of a key being held down on the TV.
    @State private var releaseHold: (() -> Void)?

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                Button {
                    guard !didRepeat else { return }
                    action(false)
                } label: {
                    label()
                }
                .buttonStyle(
                    OrbitPressStyle(
                        shape: pressShape,
                        onPressChange: { pressed in
                            if pressed { startHold() } else { release() }
                        }
                    )
                )
            } else {
                // Not a Button: inside a scroll view, Button reports
                // touch down late, and after its action on a quick tap.
                label()
                    .orbitPressed(isPressed, shape: pressShape)
                    .simultaneousGesture(touch)
                    .accessibilityElement(children: .ignore)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { action(false) }
                    // A cancelled touch never reaches onEnded.
                    .onChange(of: isTouching) { _, touching in
                        if !touching { endTouch() }
                    }
            }
        }
        .onDisappear(perform: endTouch)
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { release() }
        }
    }

    private var touch: some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($isTouching) { _, touching, _ in
                touching = true
            }
            .onChanged { value in
                if !touchHandled {
                    touchHandled = true
                    isPressed = true
                    action(false)
                    startHold()
                } else if hypot(value.translation.width, value.translation.height) > slideLimit {
                    release()
                }
            }
            .onEnded { _ in endTouch() }
    }

    private func startHold() {
        stopHold()
        didRepeat = false

        repeatTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(340))
            guard !Task.isCancelled else { return }

            didRepeat = true
            Haptics.shared.play(.repeatStart)

            if let hold {
                let touchID = UUID()
                releaseHold = { hold(touchID, false) }
                hold(touchID, true)
                return
            }

            // With accessibility text sizes this is the first press of the touch.
            var isRepeat = !dynamicTypeSize.isAccessibilitySize
            let end = ContinuousClock.now + .seconds(AppModel.longestHold)
            while !Task.isCancelled, ContinuousClock.now < end {
                action(isRepeat)
                isRepeat = true
                try? await Task.sleep(for: .milliseconds(120))
            }
        }
    }

    private func stopHold() {
        repeatTask?.cancel()
        releaseHold?()
        releaseHold = nil
    }

    private func release() {
        stopHold()
        isPressed = false
    }

    private func endTouch() {
        release()
        touchHandled = false
    }
}

/// Several keys sharing one gray capsule.
struct KeyCapsule<Content: View>: View {
    let height: CGFloat
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(spacing: 0) {
            content()
        }
        .frame(maxWidth: .infinity, minHeight: height)
        .background(Capsule().fill(Color.orbitSurface))
        .clipShape(Capsule())
        .foregroundStyle(.primary)
    }
}

struct VolumePill: View {
    var height: CGFloat = OrbitLayout.keyHeight
    let onCommand: (RemoteCommand, Bool) -> Void
    var onHold: RemoteHold?
    /// Known only for TVs that report them.
    var volume: Int?
    var isMuted: Bool?

    var body: some View {
        KeyCapsule(height: height) {
            RepeatableRemoteButton(
                pressShape: AnyShape(Rectangle()),
                action: { onCommand(.volumeDown, $0) },
                hold: onHold.map { hold in { hold(.volumeDown, $0, $1) } }
            ) {
                segment("minus")
            }
            .accessibilityLabel("Volume Down")

            divider

            Button {
                onCommand(.mute, false)
            } label: {
                segment(
                    isMuted == false ? "speaker.wave.2" : "speaker.slash",
                    value: volume.map { "\($0)%" }
                )
            }
            .buttonStyle(OrbitPressStyle(cornerRadius: 0))
            .accessibilityLabel(isMuted == true ? "Unmute" : "Mute")
            .accessibilityValue(volume.map { "Volume \($0) percent" } ?? "")

            divider

            RepeatableRemoteButton(
                pressShape: AnyShape(Rectangle()),
                action: { onCommand(.volumeUp, $0) },
                hold: onHold.map { hold in { hold(.volumeUp, $0, $1) } }
            ) {
                segment("plus")
            }
            .accessibilityLabel("Volume Up")
        }
    }

    private var divider: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.10))
            .frame(width: 1, height: height)
            .allowsHitTesting(false)
    }

    private func segment(_ systemName: String, value: String? = nil) -> some View {
        VStack(spacing: 2) {
            Image(systemName: systemName)
                .font(.system(size: value == nil ? 19 : 17, weight: .semibold))
            if let value {
                Text(value)
                    .font(.caption2.weight(.semibold))
                    .monospacedDigit()
            }
        }
        .frame(maxWidth: .infinity, minHeight: height)
        .contentShape(Rectangle())
    }
}

struct PlaybackRow: View {
    var height: CGFloat = OrbitLayout.keyHeight
    let onCommand: (RemoteCommand) -> Void

    var body: some View {
        KeyCapsule(height: height) {
            key("backward.fill", "Rewind", .rewind)
            key("play.fill", "Play", .play)
            key("pause.fill", "Pause", .pause)
            key("forward.fill", "Fast Forward", .fastForward)
        }
    }

    private func key(
        _ icon: String,
        _ accessibilityLabel: String,
        _ command: RemoteCommand
    ) -> some View {
        Button {
            onCommand(command)
        } label: {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .semibold))
                .frame(maxWidth: .infinity, minHeight: height)
                .contentShape(Rectangle())
        }
        .buttonStyle(OrbitPressStyle(cornerRadius: 0))
        .accessibilityLabel(accessibilityLabel)
    }
}

/// Buttons or Swipe, with a lock on what Pro adds.
struct RemoteModeBar: View {
    let mode: RemoteControlMode
    let isSwipeLocked: Bool
    let onSelect: (RemoteControlMode) -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 0) {
            ForEach(RemoteControlMode.allCases, id: \.self) { item in
                let isSelected = item == mode
                let isLocked = item == .touchpad && isSwipeLocked

                Button {
                    onSelect(item)
                } label: {
                    HStack(spacing: 6) {
                        Text(item.title)
                        if isLocked {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 11))
                        }
                    }
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 40)
                    .background {
                        if isSelected {
                            Capsule().fill(
                                colorScheme == .dark
                                ? Color.white.opacity(0.32)
                                : .white
                            )
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(OrbitPressStyle(cornerRadius: 20))
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .accessibilityHint(isLocked ? "Part of Orbit Pro" : "")
            }
        }
        .foregroundStyle(.primary)
        .padding(2)
        .background(Capsule().fill(Color.orbitSurface))
    }
}

/// The remote's one line of status, in the same place as the mode bar.
private struct RemoteStatusBar<Trailing: View>: View {
    let title: String
    var detail: String?
    @ViewBuilder let trailing: () -> Trailing

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        // The button goes under very large text instead of squeezing it.
        let isLarge = dynamicTypeSize.isAccessibilitySize
        let layout = isLarge
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 8))

        layout {
            VStack(alignment: .leading, spacing: 0) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                if let detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(Color.orbitSecondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            trailing()
        }
        .padding(.leading, 16)
        .padding(.trailing, isLarge ? 16 : 6)
        .padding(.vertical, isLarge ? 12 : 0)
        .frame(minHeight: 44)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(Color.orbitSurface)
        )
    }
}

/// A 32pt pill inside the 44pt status bar that still takes a 44pt touch.
private struct StatusBarButtonStyle: ButtonStyle {
    var isProminent = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(
                isProminent ? Color(uiColor: .systemBackground) : .primary
            )
            .padding(.horizontal, 16)
            .frame(minHeight: 32)
            .background(
                Capsule().fill(isProminent ? Color.primary : .orbitBackground)
            )
            .orbitPressed(configuration.isPressed, cornerRadius: 16)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
    }
}

/// Splits a connection problem into a short title for the status bar
/// and the advice that goes under it.
struct ConnectionProblem: Equatable {
    let title: String
    let advice: String?

    init(message: String?) {
        guard let message, !message.isEmpty else {
            title = "Not connected"
            advice = nil
            return
        }

        let parts = message.split(separator: ". ", maxSplits: 1)
        let first = String(parts[0])

        if first.count <= 32 {
            title = first.hasSuffix(".") ? String(first.dropLast()) : first
            advice = parts.count > 1 ? String(parts[1]) : nil
        } else {
            title = "Not connected"
            advice = message
        }
    }
}

struct TouchpadView: View {
    /// The second value is true for the further steps of one swipe.
    let onCommand: (RemoteCommand, Bool) -> Void

    @State private var steps = SwipeSteps()
    @GestureState private var isSwiping = false

    var body: some View {
        touchpadSurface
            .contentShape(
                RoundedRectangle(
                    cornerRadius: 34,
                    style: .continuous
                )
            )
            // One or the other: iOS still counts a touch that moved a little
            // as a tap, so a short swipe would also press OK.
            .gesture(
                DragGesture(minimumDistance: SwipeSteps.firstStep)
                    .updating($isSwiping) { _, swiping, _ in swiping = true }
                    .onChanged(follow)
                    .exclusively(before: TapGesture().onEnded { onCommand(.select, false) })
            )
            // Also runs when the system takes the touch away.
            .onChange(of: isSwiping) { _, swiping in
                if !swiping { steps = SwipeSteps() }
            }
            .accessibilityLabel("TV touchpad")
            .accessibilityHint(
                "Swipe to navigate. Double tap to select."
            )
            .accessibilityAction { onCommand(.select, false) }
            .accessibilityAction(named: "Up") {
                onCommand(.up, false)
            }
            .accessibilityAction(named: "Down") {
                onCommand(.down, false)
            }
            .accessibilityAction(named: "Left") {
                onCommand(.left, false)
            }
            .accessibilityAction(named: "Right") {
                onCommand(.right, false)
            }
            .accessibilityAction(named: "Select") {
                onCommand(.select, false)
            }
    }

    private var touchpadSurface: some View {
        RoundedRectangle(cornerRadius: 34, style: .continuous)
            .fill(Color.orbitSurface)
            .overlay {
                VStack(spacing: 8) {
                    Text("Swipe to move")
                        .font(.headline)
                    Text("Tap to select")
                        .font(.subheadline)
                        .foregroundStyle(Color.orbitSecondary)
                }
                .padding(16)
            }
    }

    private func follow(_ value: DragGesture.Value) {
        guard let step = steps.move(to: value.translation, at: value.time) else { return }
        onCommand(step.command, step.isRepeat)
    }
}

struct RemoteView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AppStorage(AppSettings.Keys.keepScreenAwake) private var keepScreenAwake = true
    @AppStorage(AppSettings.Keys.trialBannerDismissedFor) private var trialBannerDismissedFor: Double = 0

    @State private var mode: RemoteControlMode = .dpad
    @State private var showSettings = false
    @State private var showKeyboard = false
    @State private var showMore = false
    @State private var favoriteTask: Task<Void, Never>?
    @State private var showAppsInputs = false
    @State private var showFindTV = false
    @State private var showDevices = false
    @State private var appsInputsInitialSelection = 0
    @State private var showFeaturePro = false
    @State private var proFeature: ProFeature?
    @State private var showTrialUpgrade = false
    @State private var controlErrorToastText: String?
    @State private var controlErrorToastTask: Task<Void, Never>?
    @State private var controlErrorToastDragOffset: CGFloat = 0

    /// Trial end date the banner is currently showing, or nil: only
    /// users inside an active weekly trial see it (Yearly and Lifetime
    /// owners never do — their entitlement outranks the weekly product),
    /// in the last two days of the trial, and never again within this
    /// trial once dismissed (the stored key is the trial's own end
    /// timestamp, fixed for the whole trial; a new trial ends on a new
    /// date, so the banner returns).
    private var trialBannerEnd: Date? {
        guard appModel.purchases.activeProductID == PurchaseManager.weeklyID,
              let end = appModel.purchases.trialEndDate,
              end > .now else {
            return nil
        }

        let calendar = Calendar.current
        let days = calendar.dateComponents(
            [.day],
            from: calendar.startOfDay(for: .now),
            to: calendar.startOfDay(for: end)
        ).day ?? 0

        guard days <= 1,
              trialBannerDismissedFor != end.timeIntervalSince1970
        else {
            return nil
        }

        return end
    }

    /// Thin indeterminate bar shown while a command is in flight to
    /// the TV — quiet confirmation that a tap reached the request
    /// stage, without stealing attention from the controls.
    private var commandFlightIndicator: some View {
        ProgressView()
            .progressViewStyle(.linear)
            .tint(Color.primary.opacity(0.35))
            .scaleEffect(y: 0.6)
            .frame(maxWidth: .infinity)
    }

    // MARK: Command error toast

    /// Brief, dismissible toast for failed remote commands. Covers the
    /// failures that don't take the connection down — rejected,
    /// permission-denied, malformed response — since the inline
    /// reconnect block already speaks when the state is `.unavailable`.
    private var controlErrorToast: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.orange)
                .frame(width: 30, height: 30)
                .background(
                    Circle()
                        .fill(Color.orbitSurface)
                )

            Text(controlErrorToastText ?? "")
                .font(.footnote.weight(.semibold))
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)

            if appModel.lastFailedCommand != nil {
                Button {
                    retryFailedCommand()
                } label: {
                    Text("Retry")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                }
                .buttonStyle(.plain)
            }

            Button {
                dismissControlErrorToast()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            Capsule(style: .continuous)
                .fill(Color.orbitSurfaceRaised)
        )
        .shadow(
            color: Color.black.opacity(0.08),
            radius: 12,
            x: 0,
            y: 4
        )
        .transition(.opacity)
        .offset(x: controlErrorToastDragOffset)
        .gesture(
            DragGesture(minimumDistance: 15)
                .onChanged { value in
                    guard
                        abs(value.translation.width) >
                        abs(value.translation.height)
                    else { return }

                    controlErrorToastDragOffset =
                        value.translation.width
                }
                .onEnded { value in
                    if abs(value.translation.width) > 80 {
                        dismissControlErrorToast()
                    }

                    withAnimation(OrbitMotion.fade) {
                        controlErrorToastDragOffset = 0
                    }
                }
        )
    }

    private func presentControlErrorToast() {
        guard appModel.connectionState != .unavailable,
              let message = appModel.lastControlError else {
            return
        }

        controlErrorToastTask?.cancel()
        controlErrorToastDragOffset = 0
        controlErrorToastText = message

        UIAccessibility.post(
            notification: .announcement,
            argument: message
        )

        controlErrorToastTask = Task {
            try? await Task.sleep(for: .seconds(4))

            guard !Task.isCancelled else { return }

            controlErrorToastText = nil
        }
    }

    private func dismissControlErrorToast() {
        controlErrorToastTask?.cancel()
        controlErrorToastText = nil
    }

    private var isShowingSheet: Bool {
        showSettings || showKeyboard || showMore || showAppsInputs || showFindTV || showDevices ||
            showFeaturePro || showTrialUpgrade || appModel.requiresPairing || appModel.proGateRequested
    }

    /// Every remote key goes through here: send, then confirm by feel.
    private func press(
        _ command: RemoteCommand,
        isRepeat: Bool = false,
        feedback: OrbitFeedback? = nil
    ) {
        guard appModel.send(command, isRepeat: isRepeat), !isRepeat else { return }

        let isConfirm = command == .select || command == .power
        Haptics.shared.play(feedback ?? (isConfirm ? .confirm : .key))
    }

    /// Nil on TVs that can only take repeated presses.
    private var holdHandler: RemoteHold? {
        guard appModel.supportsNativeRemoteHold else { return nil }
        return { appModel.nativeHold($0, token: $1, pressed: $2) }
    }

    private func retryFailedCommand() {
        dismissControlErrorToast()
        Haptics.shared.play(.key)
        appModel.retryLastFailedCommand()
    }

    private func trialBar(ending end: Date) -> some View {
        RemoteStatusBar(
            title: Calendar.current.isDateInToday(end)
                ? "Trial ends today"
                : "Trial ends tomorrow",
            detail: appModel.purchases
                .product(id: PurchaseManager.weeklyID)
                .map { "Then \($0.displayPrice)/week" }
        ) {
            if let savings = yearlySavings {
                Button("See yearly") {
                    Haptics.shared.play(.key)
                    showTrialUpgrade = true
                }
                .buttonStyle(StatusBarButtonStyle())
                .accessibilityLabel("See yearly, save \(savings) percent")
            }

            Button {
                trialBannerDismissedFor = end.timeIntervalSince1970
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Color.orbitSecondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(OrbitPressStyle(cornerRadius: 22))
            .accessibilityLabel("Dismiss")
        }
    }

    /// Computed from the live StoreKit prices (weekly × 52 vs yearly,
    /// floored so the claim never overstates); nil when either price is
    /// unavailable or yearly saves nothing.
    private var yearlySavings: Int? {
        guard let yearly = appModel.purchases.product(
                id: PurchaseManager.yearlyID
              ),
              let weekly = appModel.purchases.product(
                id: PurchaseManager.weeklyID
              ),
              yearly.price > 0,
              weekly.price > 0 else {
            return nil
        }

        let savings =
            (1 - yearly.price / (weekly.price * 52)) * 100
        let percent = NSDecimalNumber(decimal: savings).rounding(
            accordingToBehavior: NSDecimalNumberHandler(
                roundingMode: .down,
                scale: 0,
                raiseOnExactness: false,
                raiseOnOverflow: false,
                raiseOnUnderflow: false,
                raiseOnDivideByZero: false
            )
        ).intValue

        return percent > 0 ? percent : nil
    }

    var body: some View {
        GeometryReader { proxy in
            // At accessibility text sizes the remote scrolls instead of
            // squeezing everything onto one screen.
            let scrolls = dynamicTypeSize.isAccessibilitySize
            let isCompact = proxy.size.height < 720
            let spacing: CGFloat = isCompact ? 8 : 12
            let keyHeight: CGFloat = isCompact ? 48 : OrbitLayout.keyHeight

            ScrollView(.vertical) {
                VStack(spacing: spacing) {
                    header

                    if appModel.shouldShowTVApprovalHint {
                        TVApprovalSteps(
                            tvName: appModel.currentDevice?.name ?? "Your TV",
                            lastStep: "Orbit connects by itself"
                        )

                        Spacer(minLength: 0)
                    } else {
                        topBar

                        if appModel.connectionState == .unavailable, !appModel.isBrieflyLost {
                            connectionAdvice
                        }

                        if !favoriteApps.isEmpty,
                           appModel.connectionState != .unavailable || appModel.isBrieflyLost {
                            FavoriteAppsRow(apps: favoriteApps, onOpen: openFavorite)
                                .modifier(RemoteControlsEnabled(
                                    isEnabled: appModel.connectionState == .connected,
                                    isDimmed: !controlsEnabled
                                ))
                        }

                        pad
                            .frame(maxWidth: 312, maxHeight: scrolls ? nil : 312)
                            .frame(maxHeight: scrolls ? nil : .infinity)
                            .modifier(RemoteControlsEnabled(isEnabled: controlsEnabled || takesEarlyPresses, isDimmed: !controlsEnabled))

                        keyRows(height: keyHeight, spacing: spacing)
                            .modifier(RemoteControlsEnabled(isEnabled: controlsEnabled || takesEarlyPresses, isDimmed: !controlsEnabled))
                    }
                }
                .padding(.horizontal, OrbitLayout.margin)
                .padding(.top, isCompact ? 4 : 8)
                .padding(.bottom, scrolls ? 24 : (isCompact ? 12 : 4))
                .frame(maxWidth: .infinity)
                .frame(
                    minHeight: scrolls ? proxy.size.height : nil,
                    maxHeight: scrolls ? nil : proxy.size.height,
                    alignment: .top
                )
                .frame(height: scrolls ? nil : proxy.size.height)
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
        }
        .animation(OrbitMotion.fade, value: mode)
        .animation(OrbitMotion.fade, value: appModel.connectionState)
        .background(Color.orbitBackground.ignoresSafeArea())
        .overlay(alignment: .bottom) {
            if controlErrorToastText != nil {
                controlErrorToast
                    .padding(.horizontal, 22)
                    .padding(.bottom, 10)
            }
        }
        .animation(
            OrbitMotion.fade,
            value: appModel.commandInFlightCount > 0
        )
        .animation(
            OrbitMotion.fade,
            value: controlErrorToastText != nil
        )
        .onChange(of: appModel.controlFailureCount) {
            _, _ in

            presentControlErrorToast()
        }
        .onChange(of: appModel.lastControlError) {
            _, newValue in

            // A successful command clears the model's error — drop the
            // toast with it rather than letting stale text linger.
            guard newValue == nil else { return }

            dismissControlErrorToast()
        }
        .sheet(isPresented: $showSettings) {
            SettingsView()
        }
        .sheet(isPresented: $showKeyboard) {
            KeyboardSheet()
        }
        .sheet(isPresented: $showAppsInputs) {
            AppsInputsView(initialSelection: appsInputsInitialSelection)
        }
        .sheet(isPresented: $showMore) {
            MoreButtonsSheet()
        }
        .sheet(isPresented: $showFindTV) {
            DiscoveryView(showsCloseButton: true)
        }
        .sheet(isPresented: $showDevices) {
            DevicesView()
        }
        .sheet(isPresented: pairingPresented) {
            TVPairingSheet()
        }
        .sheet(
            isPresented: Binding(
                get: {
                    appModel.proGateRequested
                },
                set: { presented in
                    if !presented {
                        appModel.dismissProGate()
                    }
                }
            )
        ) {
            PremiumView()
        }
        .sheet(isPresented: $showFeaturePro) {
            PremiumView(feature: proFeature)
        }
        .sheet(isPresented: $showTrialUpgrade) {
            // From the trial banner: Yearly preselected, weekly hidden —
            // an upgrade, not a second purchase.
            PremiumView(hideWeekly: true)
        }
        .modifier(ProOfferAfterFirstPress {
            guard !isShowingSheet else { return }

            UserDefaults.standard.set(
                true,
                forKey: AppSettings.Keys.postPairingPaywallShown
            )
            proFeature = nil
            showFeaturePro = true
        })
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = keepScreenAwake
            mode = preferredMode
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            appModel.releaseAllNativeHolds()
            dismissControlErrorToast()
        }
        .onChange(of: appModel.requiresPairing) { _, isRequired in
            // Only one sheet fits, and pairing is the one that matters.
            if isRequired { showMore = false }
        }
        .onChange(of: appModel.currentDevice?.id) { _, _ in
            showMore = false
            appModel.releaseAllNativeHolds()
            dismissControlErrorToast()
        }
        // Pro and what the TV can do are often known only after this opens.
        .onChange(of: preferredMode) { _, preferred in
            mode = preferred
        }
        .onChange(of: keepScreenAwake) { _, value in
            UIApplication.shared.isIdleTimerDisabled = value
        }
    }

    private var preferredMode: RemoteControlMode {
        guard appModel.purchases.isPremium else { return .dpad }

        let preferred = appModel.customization.preferences.defaultMode
        if preferred == .touchpad &&
            !appModel.currentCapabilities.contains(.touchpad) {
            return .dpad
        }

        return preferred
    }

    private var shouldShowInput: Bool {
        !appModel.purchases.isPremium ||
        appModel.customization.preferences.showInput
    }

    private var shouldShowPlayback: Bool {
        !appModel.purchases.isPremium ||
        appModel.customization.preferences.showPlayback
    }

    private var shouldShowKeyboard: Bool {
        !appModel.purchases.isPremium ||
        appModel.customization.preferences.showKeyboard
    }

    private var shouldShowApps: Bool {
        !appModel.purchases.isPremium ||
        appModel.customization.preferences.showApps
    }

    /// Starred in Apps. Part of Pro, like opening apps.
    private var favoriteApps: [RemoteFavorite] {
        guard appModel.purchases.isPremium, shouldShowApps,
              appModel.currentCapabilities.contains(.appLaunching),
              let deviceID = appModel.currentDevice?.id else { return [] }
        return appModel.favorites.favorites(for: deviceID, kind: .app)
    }

    /// One at a time: a second tap while the TV opens an app does nothing.
    private func openFavorite(_ app: RemoteFavorite) {
        guard favoriteTask == nil else { return }
        Haptics.shared.play(.key)
        favoriteTask = Task {
            defer { favoriteTask = nil }
            _ = await appModel.launch(TVApp(id: app.targetID, name: app.name))
        }
    }

    private var pairingPresented: Binding<Bool> {
        Binding(
            get: {
                appModel.requiresPairing
            },
            set: { presented in
                if !presented,
                   appModel.requiresPairing {
                    appModel.cancelPairing()
                }
            }
        )
    }

    /// Orbit is about to be back, so a press is kept for a moment.
    private var takesEarlyPresses: Bool { appModel.takesPressesWhileReconnecting }

    private var controlsEnabled: Bool {
        appModel.connectionState == .connected ||
        appModel.connectionState == .off
    }

    /// One bar, one job: a connection problem first, then the trial
    /// reminder, otherwise the choice between Buttons and Swipe.
    @ViewBuilder
    private var topBar: some View {
        switch appModel.connectionState {
        case .unavailable, .connecting:
            ConnectionStatusBar()

        case .connected, .off:
            if let end = trialBannerEnd {
                trialBar(ending: end)
            } else if appModel.currentCapabilities.contains(.touchpad) {
                RemoteModeBar(
                    mode: mode,
                    isSwipeLocked: !appModel.purchases.isPremium,
                    onSelect: selectMode
                )
            }
        }
    }

    private var connectionAdvice: some View {
        VStack(spacing: 10) {
            if let advice = ConnectionProblem(
                message: appModel.connectionMessage
            ).advice {
                Text(advice)
                    .font(.footnote)
                    .foregroundStyle(Color.orbitSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Button("Find TV Again") {
                showFindTV = true
            }
            .buttonStyle(OrbitSecondaryButtonStyle(height: 44, fillsWidth: false))
        }
        .padding(.top, 4)
    }

    @ViewBuilder
    private var pad: some View {
        if mode == .touchpad,
           appModel.currentCapabilities.contains(.touchpad) {
            TouchpadView(
                onCommand: { command, isRepeat in
                    if isRepeat {
                        guard appModel.send(command, isRepeat: true) else { return }
                        Haptics.shared.play(.selection)
                    } else {
                        press(command, feedback: command == .select ? .confirm : .selection)
                    }
                }
            )
            .aspectRatio(1, contentMode: .fit)
        } else {
            DPadView(
                onCommand: { press($0, isRepeat: $1) },
                onHold: holdHandler
            )
        }
    }

    @ViewBuilder
    private func keyRows(height: CGFloat, spacing: CGFloat) -> some View {
        let capabilities = appModel.currentCapabilities

        VStack(spacing: spacing) {
            // Side by side, or stacked when the text is very large.
            let backHome = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(spacing: spacing))
                : AnyLayout(HStackLayout(spacing: 12))

            backHome {
                Button {
                    press(.back)
                } label: {
                    Label("Back", systemImage: "arrow.uturn.backward")
                }

                Button {
                    press(.home)
                } label: {
                    Label("Home", systemImage: "house")
                }
            }
            .buttonStyle(OrbitSecondaryButtonStyle(height: height))

            if capabilities.contains(.volume) || capabilities.contains(.mute) {
                VolumePill(
                    height: height,
                    onCommand: { press($0, isRepeat: $1) },
                    onHold: holdHandler,
                    volume: appModel.liveTVState.volume,
                    isMuted: appModel.liveTVState.muted
                )
            }

            if capabilities.contains(.playback), shouldShowPlayback {
                PlaybackRow(height: height) { press($0) }
            }

            let showsInput = capabilities.contains(.inputSelection) && shouldShowInput
            let showsKeyboard = capabilities.contains(.keyboard) && shouldShowKeyboard
            let showsApps = capabilities.contains(.appLaunching) && shouldShowApps

            // Comes with the other keys once the TV's are known, not before them.
            let showsMore = capabilities.contains(.channels) &&
                appModel.currentDevice?.platform.hasMoreButtons == true

            if showsInput || showsKeyboard || showsApps || showsMore {
                KeyCapsule(height: height) {
                    if showsInput {
                        toolKey("Input", icon: "rectangle.portrait.and.arrow.right", height: height) {
                            appsInputsInitialSelection = 1
                            showAppsInputs = true
                        }
                    }

                    if showsKeyboard {
                        toolKey("Keyboard", icon: "keyboard", isPro: true, height: height) {
                            openPro(.keyboard) {
                                showKeyboard = true
                            }
                        }
                    }

                    if showsApps {
                        toolKey("Apps", icon: "square.grid.2x2", isPro: true, height: height) {
                            openPro(.apps) {
                                appsInputsInitialSelection = 0
                                showAppsInputs = true
                            }
                        }
                    }

                    if showsMore {
                        toolKey("More", icon: "ellipsis", height: height) {
                            showMore = true
                        }
                    }
                }
            }
        }
    }

    private func toolKey(
        _ title: String,
        icon: String,
        isPro: Bool = false,
        height: CGFloat,
        action: @escaping () -> Void
    ) -> some View {
        let isLocked = isPro && !appModel.purchases.isPremium

        return Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 17, weight: .medium))
                    .frame(height: 20)
                    .overlay(alignment: .topTrailing) {
                        if isLocked {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 10))
                                .offset(x: 12, y: -3)
                        }
                    }
                Text(title)
                    .font(.caption2.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            .frame(maxWidth: .infinity, minHeight: height)
            .contentShape(Rectangle())
        }
        .buttonStyle(OrbitPressStyle(cornerRadius: 0))
        .accessibilityHint(isLocked ? "Part of Orbit Pro" : "")
    }

    private func openPro(_ feature: ProFeature, action: () -> Void) {
        if appModel.purchases.isPremium {
            action()
        } else {
            proFeature = feature
            showFeaturePro = true
        }
    }

    private func selectMode(_ newMode: RemoteControlMode) {
        guard newMode != mode else { return }

        guard appModel.purchases.isPremium else {
            proFeature = .swipe
            showFeaturePro = true
            return
        }

        mode = newMode
        Haptics.shared.play(.selection)
        appModel.customization.setDefaultMode(newMode)
    }

    private var header: some View {
        HStack(spacing: 12) {
            Button {
                showDevices = true
            } label: {
                HStack(spacing: 12) {
                    OrbitBadge(symbol: .icon("tv"), size: 44)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Text(appModel.currentDevice?.name ?? "TV")
                                .font(.title3.bold())
                                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                                .minimumScaleFactor(0.75)
                            Image(systemName: "chevron.down")
                                .font(.caption.weight(.bold))
                        }

                        HStack(spacing: 7) {
                            Circle()
                                .fill(
                                    appModel.connectionState == .connected
                                    ? Color.orbitConnected
                                    : .orbitSecondary
                                )
                                .frame(width: 8, height: 8)
                            Text((appModel.isBrieflyLost ? TVConnectionState.connecting : appModel.connectionState).label)
                                .font(.footnote)
                                .foregroundStyle(Color.orbitSecondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.6)
                        }
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(OrbitPressStyle(cornerRadius: 24))
            .foregroundStyle(.primary)
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(appModel.currentDevice?.name ?? "TV")
            .accessibilityValue(appModel.connectionState.label)
            .accessibilityHint("Shows your saved TVs.")
            .accessibilityAction { showDevices = true }

            Button {
                showSettings = true
            } label: {
                OrbitBadge(symbol: .icon("gearshape"), size: 44)
            }
            .buttonStyle(OrbitPressStyle(cornerRadius: 22))
            .foregroundStyle(.primary)
            .accessibilityLabel("Settings")

            if appModel.currentCapabilities.contains(.power) {
                Button {
                    press(.power)
                } label: {
                    Image(systemName: "power")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .background(Circle().fill(Color.orbitPower))
                        .contentShape(Circle())
                }
                .buttonStyle(OrbitPressStyle(cornerRadius: 22))
                .modifier(RemoteControlsEnabled(isEnabled: controlsEnabled))
                .accessibilityLabel("Power")
            }
        }
        // Drawn over the gap below, so a sent command moves nothing.
        .overlay(alignment: .bottom) {
            if appModel.commandInFlightCount > 0 {
                commandFlightIndicator
                    .offset(y: 7)
                    .transition(.opacity)
            }
        }
    }
}

/// Offers Pro once: after the TV took its first presses and the user has
/// paused. Apart from the remote, so a press doesn't redraw every key.
private struct ProOfferAfterFirstPress: ViewModifier {
    @Environment(AppModel.self) private var appModel
    let offer: () -> Void

    func body(content: Content) -> some View {
        content.background {
            Color.clear
                .task(id: appModel.deliveredPresses) {
                    guard appModel.deliveredPresses > 0 else { return }
                    try? await Task.sleep(for: .seconds(4))
                    guard !Task.isCancelled, appModel.mayOfferPro else { return }
                    offer()
                }
        }
    }
}

/// Says why the TV can't be reached and offers the fix. Empty while
/// connected.
struct ConnectionStatusBar: View {
    @Environment(AppModel.self) private var appModel

    var body: some View {
        switch appModel.connectionState {
        case .unavailable where appModel.isBrieflyLost:
            RemoteStatusBar(title: "Reconnecting to your TV…") {
                ProgressView()
                    .padding(.trailing, 10)
            }

        case .unavailable:
            RemoteStatusBar(
                title: ConnectionProblem(message: appModel.connectionMessage).title
            ) {
                if appModel.localNetworkAccessLikelyDenied {
                    Button("Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    }
                    .buttonStyle(StatusBarButtonStyle(isProminent: true))
                } else {
                    Button("Reconnect") {
                        Haptics.shared.play(.key)
                        appModel.connectFromUserAction()
                    }
                    .buttonStyle(StatusBarButtonStyle(isProminent: true))
                    .accessibilityLabel(appModel.reconnectButtonTitle)
                }
            }

        case .connecting:
            RemoteStatusBar(
                title: appModel.connectionMessage ?? "Connecting to your TV…"
            ) {
                ProgressView()
                    .padding(.trailing, 10)
            }

        case .connected, .off:
            EmptyView()
        }
    }
}

/// Keys the TV can't receive right now are dimmed and don't respond.
struct RemoteControlsEnabled: ViewModifier {
    let isEnabled: Bool
    var isDimmed: Bool?

    func body(content: Content) -> some View {
        content
            .disabled(!isEnabled)
            .allowsHitTesting(isEnabled)
            .opacity(isDimmed ?? !isEnabled ? 0.38 : 1)
    }
}

struct TVPairingSheet: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.dismiss) private var dismiss

    @State private var code = ""
    @State private var codeLength: Int?
    @State private var isSubmitting = false
    @State private var submitTask: Task<Void, Never>?
    @State private var errorMessage: String?
    @FocusState private var codeFocused: Bool

    private var tvName: String {
        appModel.currentDevice?.name ?? "TV"
    }

    var body: some View {
        NavigationStack {
            Group {
                if let shownCodeLength {
                    codeScreen(length: shownCodeLength)
                } else {
                    approveScreen
                }
            }
            .onChange(of: shownCodeLength, initial: true) { _, length in
                codeLength = length
            }
            .animation(OrbitMotion.fade, value: errorMessage)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                OrbitBarItem(placement: .topBarLeading) {
                    submitTask?.cancel()
                    appModel.cancelPairing()
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .accessibilityLabel("Cancel")
                }
            }
        }
        .tint(.primary)
        .presentationDetents([.large])
        .interactiveDismissDisabled(isSubmitting)
        .onDisappear { submitTask?.cancel() }
    }

    /// Pairing ends before the sheet has closed, so the code screen stays
    /// until it's gone instead of turning into the approval screen.
    private var shownCodeLength: Int? {
        switch appModel.pairingRequirement {
        case .pin(let length, _): length ?? 6
        case .confirmation: nil
        case .none: codeLength
        }
    }

    private var usesDigitsOnly: Bool {
        [.fireTV, .vizio, .lgWebOS].contains(appModel.currentDevice?.platform ?? .unknown)
    }

    /// LG codes vary in length, so Pair works before every box is filled.
    private func isComplete(_ code: String, length: Int) -> Bool {
        appModel.currentDevice?.platform == .lgWebOS ? LGWebOSAdapter.validCode(code) : code.count == length
    }

    // MARK: Code

    private func codeScreen(length: Int) -> some View {
        OrbitScreen {
            OrbitHero(
                title: "Enter the Code",
                message: "It’s on your \(tvName) screen."
            )
            // Keeps Pair above the keyboard on an iPhone SE.
            .padding(.top, OrbitLayout.isSmallPhone ? -OrbitLayout.heroTop : 0)

            VStack(spacing: 16) {
                PairingCodeField(
                    code: $code,
                    length: length,
                    digitsOnly: usesDigitsOnly,
                    hasError: errorMessage != nil
                )
                .focused($codeFocused)
                .disabled(isSubmitting || errorMessage != nil)

                if let errorMessage {
                    OrbitErrorText(errorMessage)
                }

                Button {
                    if errorMessage == nil {
                        submit(.pin(code))
                    } else {
                        requestNewCode()
                    }
                } label: {
                    if isSubmitting {
                        ProgressView()
                            .accessibilityLabel("Pairing")
                    } else {
                        Text(errorMessage == nil ? "Pair" : "Try Again")
                    }
                }
                .buttonStyle(OrbitPrimaryButtonStyle())
                .disabled(
                    isSubmitting ||
                    (errorMessage == nil && !isComplete(code, length: length))
                )
            }
        } footer: {}
        .task {
            // The sheet has to settle before the keyboard can open.
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            codeFocused = true
        }
    }

    /// The TV drops its pairing session after a wrong code, so trying
    /// again means asking it for a new one.
    private func requestNewCode() {
        guard !isSubmitting else { return }

        isSubmitting = true
        Haptics.shared.play(.key)

        submitTask = Task {
            let restarted = await appModel.restartPairing()

            guard !Task.isCancelled else { return }

            isSubmitting = false

            if restarted {
                code = ""
                errorMessage = nil
                try? await Task.sleep(for: .milliseconds(50))
                codeFocused = true
            } else {
                fail()
            }
        }
    }

    // MARK: Approval

    private var approveScreen: some View {
        OrbitScreen {
            TVApprovalSteps(
                tvName: tvName,
                lastStep: "Then tap the button below"
            )

            if let errorMessage {
                OrbitErrorText(errorMessage)
            }
        } footer: {
            Button {
                submit(.confirmed)
            } label: {
                if isSubmitting {
                    ProgressView()
                        .accessibilityLabel("Pairing")
                } else {
                    Text("I Approved It")
                }
            }
            .buttonStyle(OrbitPrimaryButtonStyle())
            .disabled(isSubmitting || !appModel.requiresPairing)
        }
    }

    // MARK: Submit

    private func submit(_ response: TVPairingResponse) {
        guard !isSubmitting else { return }

        isSubmitting = true
        errorMessage = nil

        submitTask = Task {
            let success = await appModel.submitPairing(response)

            guard !Task.isCancelled else { return }

            isSubmitting = false

            if success {
                Haptics.shared.play(.success)
                dismiss()
            } else {
                fail()
            }
        }
    }

    private func fail() {
        let message = appModel.lastControlError ??
            "Pairing failed. Check the TV and try again."
        errorMessage = message
        Haptics.shared.play(.failure)
        UIAccessibility.post(notification: .announcement, argument: message)
    }
}

/// How to let Orbit in on a TV that asks for permission.
struct TVApprovalSteps: View {
    let tvName: String
    let lastStep: String

    var body: some View {
        VStack(spacing: OrbitLayout.isSmallPhone ? 20 : 32) {
            OrbitHero(
                title: "Approve on Your TV",
                message: "\(tvName) is asking for permission."
            )

            OrbitFactList {
                OrbitFact(
                    symbol: .number(1),
                    title: "Look at your TV",
                    detail: "A message from Orbit is showing"
                )
                OrbitFact(
                    symbol: .number(2),
                    title: "Choose Allow",
                    detail: "Use the TV’s own remote"
                )
                OrbitFact(
                    symbol: .number(3),
                    title: "Come back here",
                    detail: lastStep
                )
            }
        }
    }
}

/// One box per character, with a single real text field on top so
/// typing, paste, delete and VoiceOver all work normally.
private struct PairingCodeField: View {
    @Binding var code: String
    let length: Int
    let digitsOnly: Bool
    let hasError: Bool

    var body: some View {
        let characters = Array(code)

        HStack(spacing: 8) {
            ForEach(0..<length, id: \.self) { index in
                let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)

                Text(index < characters.count ? String(characters[index]) : " ")
                    .font(.title.weight(.semibold))
                    .minimumScaleFactor(0.5)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, minHeight: 64)
                    .background(
                        shape.fill(hasError ? Color.orbitErrorSurface : .orbitSurface)
                    )
                    .overlay {
                        if !hasError, index == characters.count {
                            shape.strokeBorder(Color.primary, lineWidth: 2)
                        }
                    }
            }
        }
        .accessibilityHidden(true)
        .overlay {
            // A placeholder would show through the empty boxes.
            TextField("", text: $code)
                .textFieldStyle(.plain)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .keyboardType(.asciiCapable)
                .foregroundStyle(.clear)
                .tint(.clear)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .accessibilityLabel("Pairing code")
                .accessibilityHint("\(length) characters, shown on your TV")
        }
        .onChange(of: code) { _, newValue in
            let filtered = TVPairingCode.normalized(
                newValue,
                length: length,
                decimalOnly: digitsOnly
            )
            if filtered != newValue { code = filtered }
        }
    }
}

struct KeyboardSheet: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.dismiss) private var dismiss

    @State private var text = ""
    @State private var errorMessage: String?
    @State private var sendTask: Task<Void, Never>?
    @State private var isSending = false
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                TextField("Type on your TV…", text: $text)
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 16)
                    .frame(minHeight: 54)
                    .orbitRaisedPanel(
                        cornerRadius: 16
                    )
                    .focused($focused)
                    .submitLabel(.send)
                    .onSubmit {
                        send()
                    }

                Text("First open a search box or text field on your TV, then type here.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if let errorMessage {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Spacer()
            }
            .padding(20)
            .background(
                Color.orbitBackground
                    .ignoresSafeArea()
            )
            .navigationTitle("Keyboard")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") {
                        dismiss()
                    }
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button("Send") {
                        send()
                    }
                    .disabled(text.isEmpty || isSending)
                }
            }
            .task {
                try? await Task.sleep(nanoseconds: 280_000_000)
                guard !Task.isCancelled else { return }
                focused = true
            }
        }
        .presentationDetents([.medium, .large])
        .onDisappear { sendTask?.cancel() }
    }

    private func send() {
        let value = text
        guard !value.isEmpty, !isSending else { return }

        isSending = true
        errorMessage = nil

        sendTask = Task {
            defer { isSending = false }

            do {
                try await appModel.send(text: value)
                guard !Task.isCancelled else { return }
                // Keep anything typed while this was on its way.
                if text == value { text = "" }
                Haptics.shared.play(.key)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                Haptics.shared.play(.failure)
                errorMessage =
                    "Couldn’t send that text. Make sure the TV is connected and a text field is open."
            }
        }
    }
}

struct AppsInputsView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.dismiss) private var dismiss

    @State private var selection: Int
    @State private var apps: [TVApp] = []
    @State private var inputs: [TVInput] = []
    /// The list on screen belongs to this request; any other is loading.
    @State private var completedRequest: CatalogRequest?
    @State private var reloadRevision = 0
    @State private var actionTask: Task<Void, Never>?
    @State private var actionError: String?
    @State private var showPro = false

    private struct CatalogRequest: Equatable {
        let deviceID: String?
        let state: TVConnectionState
        let section: Int
        let isSupported: Bool
        let revision: Int
    }

    private var request: CatalogRequest {
        CatalogRequest(
            deviceID: currentDeviceID,
            state: appModel.connectionState,
            section: selection,
            isSupported: appModel.currentCapabilities.contains(
                selection == 0 ? .appLaunching : .inputSelection
            ),
            revision: reloadRevision
        )
    }

    private var noAppsMessage: String {
        guard request.isSupported, appModel.connectionState == .connected,
              appModel.currentDevice?.platform == .samsung else {
            return "Make sure the TV is connected, then try again."
        }
        return "Your Samsung TV didn’t name any apps Orbit knows. Press Home on the remote to open them on the TV."
    }

    private var showsShortcuts: Bool {
        appModel.currentCapabilities.contains(.appShortcuts)
    }

    init(initialSelection: Int = 0) {
        _selection = State(initialValue: initialSelection)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Picker("Type", selection: $selection) {
                    Text("Apps").tag(0)
                    Text("Inputs").tag(1)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 20)

                if let actionError {
                    OrbitErrorText(actionError, font: .footnote)
                        .padding(.horizontal, 20)
                }

                if completedRequest != request {
                    ProgressView()
                        .frame(maxHeight: .infinity)
                } else if selection == 0 {
                    if !request.isSupported || apps.isEmpty {
                        emptyState(
                            title: "No apps available",
                            message: noAppsMessage
                        )
                    } else {
                        if showsShortcuts {
                            Text("Shortcuts open supported links on your TV. Installed apps and launch success can’t be checked.")
                                .font(.footnote)
                                .foregroundStyle(Color.orbitSecondary)
                                .padding(.horizontal, 20)
                        }
                        appsList
                    }
                } else {
                    if !request.isSupported || inputs.isEmpty {
                        emptyState(
                            title: "No inputs available",
                            message:
                                "Make sure the TV is connected, then try again."
                        )
                    } else {
                        inputsList
                    }
                }
            }
            .background(
                Color.orbitBackground
                    .ignoresSafeArea()
            )
            .navigationTitle("Apps & Inputs")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") {
                        dismiss()
                    }
                }
            }
            .task(id: request) {
                await reload(request)
            }
            .onChange(of: currentDeviceID) { _, _ in
                actionTask?.cancel()
                actionError = nil
            }
            .onChange(of: selection) { _, _ in
                actionError = nil
            }
        }
        .sheet(isPresented: $showPro) {
            PremiumView()
        }
        .presentationDetents([.medium, .large])
        .onDisappear { actionTask?.cancel() }
    }

    @ViewBuilder
    private func emptyState(
        title: String,
        message: String
    ) -> some View {
        ContentUnavailableView {
            Label(title, systemImage: "tv")
        } description: {
            Text(message)
        } actions: {
            Button("Try Again") {
                reloadRevision += 1
            }
            .buttonStyle(.borderedProminent)
            .tint(.primary)
        }
        .frame(maxHeight: .infinity)
    }

    @MainActor
    private func reload(_ wanted: CatalogRequest) async {
        guard wanted.isSupported, wanted.state == .connected else {
            guard !Task.isCancelled, wanted == request else { return }
            apps = []
            inputs = []
            completedRequest = wanted
            return
        }

        if wanted.section == 0 {
            let loaded = await appModel.apps()
            guard !Task.isCancelled, wanted == request else { return }
            apps = loaded
        } else {
            let loaded = await appModel.inputs()
            guard !Task.isCancelled, wanted == request else { return }
            inputs = loaded
        }
        completedRequest = wanted
    }

    /// Closes only once the TV took it; otherwise says what went wrong.
    private func perform(_ operation: @escaping @MainActor () async -> Bool) {
        guard actionTask == nil else { return }

        let deviceID = currentDeviceID
        actionError = nil
        Haptics.shared.play(.key)

        actionTask = Task {
            defer { actionTask = nil }

            let succeeded = await operation()

            guard !Task.isCancelled, deviceID == currentDeviceID else { return }

            if succeeded {
                dismiss()
            } else {
                Haptics.shared.play(.failure)
                actionError = appModel.lastControlError ??
                    "The TV didn’t respond. Check the connection and try again."
            }
        }
    }

    private var currentDeviceID: String? {
        appModel.currentDevice?.id
    }

    private var favoriteApps: [RemoteFavorite] {
        guard appModel.purchases.isPremium,
              let currentDeviceID else {
            return []
        }

        return appModel.favorites.favorites(
            for: currentDeviceID,
            kind: .app
        )
    }

    private var favoriteInputs: [RemoteFavorite] {
        guard appModel.purchases.isPremium,
              let currentDeviceID else {
            return []
        }

        return appModel.favorites.favorites(
            for: currentDeviceID,
            kind: .input
        )
    }

    private var appsList: some View {
        List {
            if !favoriteApps.isEmpty {
                Section("Favorites") {
                    ForEach(favoriteApps) { favorite in
                        Button {
                            perform {
                                await appModel.launch(
                                    TVApp(
                                        id: favorite.targetID,
                                        name: favorite.name
                                    )
                                )
                            }
                        } label: {
                            Label(favorite.name, systemImage: "star.fill")
                        }
                        .foregroundStyle(.primary)
                    }
                }
            }

            Section(showsShortcuts ? "App shortcuts" : favoriteApps.isEmpty ? "Apps" : "All Apps") {
                ForEach(apps) { app in
                    HStack(spacing: 12) {
                        Button(app.name) {
                            perform {
                                await appModel.launch(app)
                            }
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)

                        if let currentDeviceID {
                            Button {
                                if appModel.purchases.isPremium {
                                    appModel.favorites.toggle(
                                        deviceID: currentDeviceID,
                                        favorite: RemoteFavorite(
                                            kind: .app,
                                            targetID: app.id,
                                            name: app.name
                                        )
                                    )
                                    Haptics.shared.play(.selection)
                                } else {
                                    showPro = true
                                }
                            } label: {
                                Image(
                                    systemName:
                                        appModel.purchases.isPremium &&
                                        appModel.favorites.contains(
                                            deviceID: currentDeviceID,
                                            kind: .app,
                                            targetID: app.id
                                        )
                                        ? "star.fill"
                                        : "star"
                                )
                                .frame(width: 44, height: 44)
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(.primary)
                            .accessibilityLabel(
                                appModel.purchases.isPremium
                                ? (
                                    appModel.favorites.contains(
                                        deviceID: currentDeviceID,
                                        kind: .app,
                                        targetID: app.id
                                    )
                                    ? "Remove \(app.name) from favorites"
                                    : "Add \(app.name) to favorites"
                                )
                                : "Add \(app.name) to favorites with Orbit Pro"
                            )
                        }
                    }
                }
            }
        }
        .listStyle(.plain)
        .disabled(actionTask != nil)
        .scrollContentBackground(.hidden)
        .background(Color.orbitBackground)
    }

    private var inputsList: some View {
        List {
            if !favoriteInputs.isEmpty {
                Section("Favorites") {
                    ForEach(favoriteInputs) { favorite in
                        Button {
                            perform {
                                await appModel.select(
                                    TVInput(
                                        id: favorite.targetID,
                                        name: favorite.name
                                    )
                                )
                            }
                        } label: {
                            Label(favorite.name, systemImage: "star.fill")
                        }
                        .foregroundStyle(.primary)
                    }
                }
            }

            Section(favoriteInputs.isEmpty ? "Inputs" : "All Inputs") {
                ForEach(inputs) { input in
                    HStack(spacing: 12) {
                        Button(input.name) {
                            perform {
                                await appModel.select(input)
                            }
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)

                        if let currentDeviceID {
                            Button {
                                if appModel.purchases.isPremium {
                                    appModel.favorites.toggle(
                                        deviceID: currentDeviceID,
                                        favorite: RemoteFavorite(
                                            kind: .input,
                                            targetID: input.id,
                                            name: input.name
                                        )
                                    )
                                    Haptics.shared.play(.selection)
                                } else {
                                    showPro = true
                                }
                            } label: {
                                Image(
                                    systemName:
                                        appModel.purchases.isPremium &&
                                        appModel.favorites.contains(
                                            deviceID: currentDeviceID,
                                            kind: .input,
                                            targetID: input.id
                                        )
                                        ? "star.fill"
                                        : "star"
                                )
                                .frame(width: 44, height: 44)
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(.primary)
                            .accessibilityLabel(
                                appModel.purchases.isPremium
                                ? (
                                    appModel.favorites.contains(
                                        deviceID: currentDeviceID,
                                        kind: .input,
                                        targetID: input.id
                                    )
                                    ? "Remove \(input.name) from favorites"
                                    : "Add \(input.name) to favorites"
                                )
                                : "Add \(input.name) to favorites with Orbit Pro"
                            )
                        }
                    }
                }
            }
        }
        .listStyle(.plain)
        .disabled(actionTask != nil)
        .scrollContentBackground(.hidden)
        .background(Color.orbitBackground)
    }
}

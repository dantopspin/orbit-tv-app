import SwiftUI
import UIKit

struct DPadView: View {
    let onCommand: (RemoteCommand, Bool) -> Void
    var onHold: ((RemoteCommand, UUID, Bool) -> Void)? = nil

    var body: some View {
        GeometryReader { proxy in
            let size = min(proxy.size.width, proxy.size.height)
            let radius = size * 0.34

            ZStack {
                Circle()
                    .fill(Color.orbitSurface)
                        .orbitShadow(.hero)

                Circle()
                    .fill(Color.primary.opacity(0.035))
                    .frame(
                        width: size * 0.39,
                        height: size * 0.39
                    )

                DirectionButton(systemName: "chevron.up", command: .up, onCommand: onCommand, onHold: onHold)
                    .offset(y: -radius)
                DirectionButton(systemName: "chevron.down", command: .down, onCommand: onCommand, onHold: onHold)
                    .offset(y: radius)
                DirectionButton(systemName: "chevron.left", command: .left, onCommand: onCommand, onHold: onHold)
                    .offset(x: -radius)
                DirectionButton(systemName: "chevron.right", command: .right, onCommand: onCommand, onHold: onHold)
                    .offset(x: radius)

                Button {
                    onCommand(.select, false)
                } label: {
                    Text("OK")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.primary)
                        .frame(width: size * 0.32, height: size * 0.32)
                        .background(
                            Circle()
                                .fill(Color.orbitSurfaceRaised)
                        )
                        .orbitShadow(.control)
                }
                .buttonStyle(OrbitPressStyle(cornerRadius: size))
                .accessibilityLabel("OK")
            }
        }
        .aspectRatio(1, contentMode: .fit)
    }
}

private struct DirectionButton: View {
    let systemName: String
    let command: RemoteCommand
    let onCommand: (RemoteCommand, Bool) -> Void
    var onHold: ((RemoteCommand, UUID, Bool) -> Void)? = nil

    private var accessibilityName: String {
        switch command {
        case .up: return "Up"
        case .down: return "Down"
        case .left: return "Left"
        case .right: return "Right"
        default: return "Direction"
        }
    }

    var body: some View {
        RepeatableRemoteButton(
            action: { isRepeat in
                onCommand(command, isRepeat)
            },
            hold: onHold.map { handler in { token, pressed in handler(command, token, pressed) } }
        ) {
            Image(systemName: systemName)
                .font(.system(size: 17, weight: .semibold))
                .frame(width: 56, height: 56)
                .contentShape(Circle())
        }
        .buttonStyle(OrbitPressStyle(cornerRadius: 28))
        .foregroundStyle(.primary)
        .accessibilityLabel(accessibilityName)
    }
}

private struct RepeatableRemoteButton<Label: View>: View {
    let action: (Bool) -> Void
    var hold: ((UUID, Bool) -> Void)? = nil
    @ViewBuilder let label: () -> Label

    @Environment(\.scenePhase) private var scenePhase
    @State private var repeatTask: Task<Void, Never>?
    @State private var releaseHold: (() -> Void)?
    @State private var didRepeat = false
    @State private var cancelledByDrag = false
    @State private var resetSuppressionTask: Task<Void, Never>?

    var body: some View {
        Button {
            guard !didRepeat, !cancelledByDrag else { return }
            action(false)
        } label: {
            label()
        }
        .onLongPressGesture(
            minimumDuration: 0.34,
            maximumDistance: 44
        ) {
            guard !cancelledByDrag else { return }
            resetSuppressionTask?.cancel()
            didRepeat = true
            if let hold {
                let token = UUID()
                releaseHold = { hold(token, false) }
                hold(token, true)
            } else {
                beginRepeating()
            }
        } onPressingChanged: { isPressing in
            if !isPressing {
                endRepeating()
            }
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 44)
                .onChanged { _ in
                    if didRepeat {
                        cancelledByDrag = true
                        releaseNativeHold()
                        repeatTask?.cancel()
                        repeatTask = nil
                    }
                }
                .onEnded { _ in
                    if cancelledByDrag { endRepeating() }
                }
        )
        .onDisappear { stopRepeating() }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { stopRepeating() }
        }
    }

    private func releaseNativeHold() {
        let release = releaseHold
        releaseHold = nil
        release?()
    }

    private func stopRepeating() {
        releaseNativeHold()
        repeatTask?.cancel()
        repeatTask = nil
        resetSuppressionTask?.cancel()
        resetSuppressionTask = nil
        didRepeat = false
        cancelledByDrag = false
    }

    private func beginRepeating() {
        repeatTask?.cancel()

        repeatTask = Task { @MainActor in
            action(true)

            while !Task.isCancelled {
                try? await Task.sleep(
                    nanoseconds: 120_000_000
                )

                guard !Task.isCancelled else {
                    return
                }

                action(true)
            }
        }
    }

    private func endRepeating() {
        releaseNativeHold()
        repeatTask?.cancel()
        repeatTask = nil

        guard didRepeat || cancelledByDrag else { return }

        // Keep suppression alive through the Button release callback so a
        // long press does not generate an extra discrete tap on release.
        resetSuppressionTask?.cancel()
        resetSuppressionTask = Task { @MainActor in
            try? await Task.sleep(
                nanoseconds: 80_000_000
            )
            guard !Task.isCancelled else { return }
            didRepeat = false
            cancelledByDrag = false
        }
    }
}

struct RoundRemoteButton: View {
    let systemName: String
    var label: String? = nil
    var destructivePower = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: systemName)
                    .font(.system(size: 18, weight: .semibold))

                if let label {
                    Text(label)
                        .font(.caption2)
                }
            }
            .foregroundStyle(destructivePower ? Color.orbitOnPower : Color.primary)
            .frame(width: 58, height: 58)
            .background(
                Circle()
                    .fill(
                        destructivePower
                        ? Color.orbitPower
                        : Color.orbitSurface
                    )
            )
                        .orbitShadow(destructivePower ? .power : .control)
        }
        .buttonStyle(OrbitPressStyle(cornerRadius: 29))
        .accessibilityLabel(label ?? (destructivePower ? "Power" : "Remote control"))
    }
}

struct VolumePill: View {
    let onCommand: (RemoteCommand, Bool) -> Void
    var onHold: ((RemoteCommand, UUID, Bool) -> Void)? = nil
    var volume: Int? = nil
    var muted: Bool? = nil

    var body: some View {
        HStack(spacing: 0) {
            SegmentButton(
                systemName: "minus",
                accessibilityLabel: "Volume Down",
                repeats: true,
                action: { isRepeat in
                    onCommand(.volumeDown, isRepeat)
                },
                hold: onHold.map { handler in { token, pressed in handler(.volumeDown, token, pressed) } }
            )
            SegmentButton(
                systemName: muted == false ? "speaker.wave.2.fill" : "speaker.slash.fill",
                accessibilityLabel: muted == true ? "Unmute" : "Mute",
                repeats: false,
                action: { _ in
                    onCommand(.mute, false)
                },
                value: volume.map { "\($0)%" }
            )
            SegmentButton(
                systemName: "plus",
                accessibilityLabel: "Volume Up",
                repeats: true,
                action: { isRepeat in
                    onCommand(.volumeUp, isRepeat)
                },
                hold: onHold.map { handler in { token, pressed in handler(.volumeUp, token, pressed) } }
            )
        }
        .frame(height: OrbitDesign.primaryButtonHeight)
        .background(
            Capsule()
                .fill(Color.orbitSurface)
        )
                .overlay {
            GeometryReader { proxy in
                let third =
                    proxy.size.width / 3

                Path { path in
                    path.move(
                        to: CGPoint(
                            x: third,
                            y: 12
                        )
                    )
                    path.addLine(
                        to: CGPoint(
                            x: third,
                            y: proxy.size.height - 12
                        )
                    )
                    path.move(
                        to: CGPoint(
                            x: third * 2,
                            y: 12
                        )
                    )
                    path.addLine(
                        to: CGPoint(
                            x: third * 2,
                            y: proxy.size.height - 12
                        )
                    )
                }
                .stroke(
                    Color.orbitSeparator,
                    lineWidth: 0.5
                )
            }
            .allowsHitTesting(false)
        }
        .orbitShadow(.control)
    }
}

private struct SegmentButton: View {
    let systemName: String
    let accessibilityLabel: String
    let repeats: Bool
    let action: (Bool) -> Void
    var hold: ((UUID, Bool) -> Void)? = nil
    var value: String? = nil

    var body: some View {
        Group {
            if repeats {
                RepeatableRemoteButton(
                    action: action,
                    hold: hold
                ) {
                    segmentLabel
                }
            } else {
                Button {
                    action(false)
                } label: {
                    segmentLabel
                }
            }
        }
        .buttonStyle(OrbitPressStyle(cornerRadius: 24))
        .foregroundStyle(.primary)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(value ?? "")
    }

    private var segmentLabel: some View {
        VStack(spacing: 2) {
            Image(systemName: systemName)
                .font(.system(size: 17, weight: .semibold))
            if let value {
                Text(value).font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct PlaybackRow: View {
    let onCommand: (RemoteCommand) -> Void

    var body: some View {
        HStack(spacing: 10) {
            mini("backward.fill", "Rewind", .rewind)
            mini("play.fill", "Play", .play)
            mini("pause.fill", "Pause", .pause)
            mini("forward.fill", "Fast Forward", .fastForward)
        }
    }

    private func mini(_ icon: String, _ accessibilityLabel: String, _ command: RemoteCommand) -> some View {
        Button {
            onCommand(command)
        } label: {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .frame(maxWidth: .infinity)
                .frame(minHeight: 46)
                .background(
                    Capsule()
                        .fill(Color.orbitSurface)
                )
                        .orbitShadow(.control)
        }
        .buttonStyle(OrbitPressStyle(cornerRadius: 23))
        .foregroundStyle(.primary)
        .accessibilityLabel(accessibilityLabel)
    }
}

struct TouchpadView: View {
    let onCommand: (RemoteCommand) -> Void

    var body: some View {
        touchpadSurface
            .contentShape(
                RoundedRectangle(
                    cornerRadius: 34,
                    style: .continuous
                )
            )
            .onTapGesture {
                onCommand(.select)
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 18)
                    .onEnded(handleDrag)
            )
            .accessibilityLabel("TV touchpad")
            .accessibilityHint(
                "Swipe to navigate. Double tap to select."
            )
            .accessibilityAction(named: "Up") {
                onCommand(.up)
            }
            .accessibilityAction(named: "Down") {
                onCommand(.down)
            }
            .accessibilityAction(named: "Left") {
                onCommand(.left)
            }
            .accessibilityAction(named: "Right") {
                onCommand(.right)
            }
            .accessibilityAction(named: "Select") {
                onCommand(.select)
            }
    }

    private var touchpadSurface: some View {
        ZStack {
            RoundedRectangle(
                cornerRadius: 34,
                style: .continuous
            )
            .fill(Color.orbitSurface)
                        .orbitShadow(.floating)

            VStack(spacing: 10) {
                touchTarget

                Text("Swipe to navigate")
                    .font(
                        .subheadline.weight(.semibold)
                    )

                Text("Tap to select")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var touchTarget: some View {
        ZStack {
            Circle()
                .fill(
                    Color.orbitSubtleSurface
                )

            Image(systemName: "hand.draw")
                .font(
                    .system(
                        size: 26,
                        weight: .light
                    )
                )
        }
        .frame(
            width: 70,
            height: 70
        )
    }

    private func handleDrag(
        _ value: DragGesture.Value
    ) {
        let dx = value.translation.width
        let dy = value.translation.height

        guard max(abs(dx), abs(dy)) > 24 else {
            return
        }

        if abs(dx) > abs(dy) {
            onCommand(
                dx > 0
                ? .right
                : .left
            )
        } else {
            onCommand(
                dy > 0
                ? .down
                : .up
            )
        }
    }
}

private struct RemoteCommandActivity: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if appModel.commandInFlightCount > 0 {
            Group {
                if reduceMotion {
                    Capsule()
                        .fill(Color.orbitSeparator)
                        .frame(height: 2)
                } else {
                    ProgressView()
                        .progressViewStyle(.linear)
                        .tint(Color.primary.opacity(0.35))
                        .scaleEffect(y: 0.6)
                }
            }
            .frame(maxWidth: .infinity)
            .accessibilityHidden(true)
        }
    }
}

private struct RemoteViewportHeightModifier: ViewModifier {
    let fillsAvailableHeight: Bool
    let availableHeight: CGFloat

    @ViewBuilder
    func body(content: Content) -> some View {
        if fillsAvailableHeight {
            content.frame(
                height: availableHeight,
                alignment: .top
            )
        } else {
            content.frame(
                minHeight: availableHeight,
                alignment: .top
            )
        }
    }
}

struct RemoteView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AppStorage(AppSettings.Keys.keepScreenAwake) private var keepScreenAwake = true
    @AppStorage(AppSettings.Keys.trialBannerDismissedFor) private var trialBannerDismissedFor: Double = 0

    @State private var mode: RemoteControlMode = .dpad
    @State private var showMore = false
    @State private var showKeyboard = false
    @State private var showAppsInputs = false
    @State private var showFindTV = false
    @State private var showDevices = false
    @State private var appsInputsInitialSelection = 0
    @State private var showFeaturePro = false
    @State private var proFeatureHeadline: String?
    @State private var showTrialUpgrade = false

    /// Session-scoped: tracks whether the trial banner has already
    /// slid into position, so the entrance plays once per view instead
    /// of on every entitlement refresh that re-renders it.
    @State private var trialBannerInPosition = false
    @State private var controlErrorToastText: String?
    @State private var controlErrorToastTask: Task<Void, Never>?
    @State private var controlErrorToastDragOffset: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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

    private var showTrialBanner: Bool {
        trialBannerEnd != nil
    }

    /// "Trial ends tomorrow" banner with a Switch-to-Yearly button —
    /// shown only to users inside an active weekly trial. Switching is
    /// an upgrade within the same subscription group, applied by Apple
    /// immediately with a prorated refund — not a second purchase.
    /// Thin indeterminate bar shown while a command is in flight to
    /// the TV — quiet confirmation that a tap reached the request
    /// stage, without stealing attention from the controls.
    // MARK: Command error toast

    /// Brief, dismissible toast for failed remote commands. Covers the
    /// failures that don't take the connection down — rejected,
    /// permission-denied, malformed response — since the inline
    /// reconnect block already speaks when the state is `.unavailable`.
    private var controlErrorToast: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.orbitWarning)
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
        .orbitShadow(.floating)
        .transition(
            reduceMotion
            ? .opacity
            : .move(edge: .bottom)
                .combined(with: .opacity)
        )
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

                    withAnimation(
                        .spring(response: 0.3, dampingFraction: 0.75)
                    ) {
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
        controlErrorToastTask = nil
        controlErrorToastText = nil
        controlErrorToastDragOffset = 0
    }

    private func retryFailedCommand() {
        dismissControlErrorToast()
        appModel.retryLastFailedCommand()
    }

    // MARK: Forget-undo snackbar

    @ViewBuilder
    private var forgetUndoSnackbar: some View {
        if let undo = appModel.pendingForgetUndo {
            HStack(spacing: 12) {
                Image(systemName: "tv")
                    .font(.subheadline.weight(.semibold))
                    .frame(width: 30, height: 30)
                    .background(
                        Circle()
                            .fill(Color.orbitSurface)
                    )

                VStack(alignment: .leading, spacing: 1) {
                    Text("Forgot \(undo.deviceName)")
                        .font(.footnote.weight(.semibold))
                        .lineLimit(1)

                    Text("Reconnect anytime from the menu.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                Button("Undo") {
                    appModel.undoForget()
                }
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(
                Capsule(style: .continuous)
                    .fill(Color.orbitSurfaceRaised)
            )
                        .orbitShadow(.floating)
            .transition(
                reduceMotion
                ? .opacity
                : .move(edge: .bottom)
                    .combined(with: .opacity)
            )
        }
    }

    private var trialBanner: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "sparkles")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.orbitSuccess)
                    .frame(width: 30, height: 30)
                    .background(
                        Circle()
                            .fill(Color.orbitSuccess.opacity(0.12))
                    )

                Text(trialBannerTitle)
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, alignment: .leading)

                Button {
                    if let end = trialBannerEnd {
                        trialBannerDismissedFor =
                            end.timeIntervalSince1970
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.tertiary)
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Dismiss")
            }

            if let switchTitle = trialSwitchTitle {
                Button(switchTitle) {
                    Haptics.shared.tap()
                    showTrialUpgrade = true
                }
                .buttonStyle(
                    OrbitPrimaryButtonStyle(height: 40)
                )
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(
                cornerRadius: 16,
                style: .continuous
            )
            .fill(Color.orbitSurface)
        )
            }

    private var trialBannerTitle: String {
        let when = trialBannerEndsToday ? "today" : "tomorrow"

        guard let weekly = appModel.purchases.product(
            id: PurchaseManager.weeklyID
        ) else {
            return "Your free trial ends \(when)."
        }

        return "Your free trial ends \(when). Then \(weekly.displayPrice)/week."
    }

    /// "Switch to Yearly · Save 85%" — percent computed from the live
    /// StoreKit prices (weekly × 52 vs yearly, floored so the claim
    /// never overstates); hidden when either price is unavailable.
    private var trialSwitchTitle: String? {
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

        guard percent > 0 else { return nil }
        return "Switch to Yearly · Save \(percent)%"
    }

    private var trialBannerEndsToday: Bool {
        guard let end = trialBannerEnd else { return true }
        return Calendar.current.isDateInToday(end)
    }

    @ViewBuilder
    private var connectionNotice: some View {
                if let message = appModel.connectionMessage {
                    VStack(spacing: 10) {
                        if appModel.shouldShowTVApprovalHint {
                            HStack(spacing: 12) {
                                Image(systemName: "tv")
                                    .font(.title3)

                                Text(message)
                                    .font(.subheadline.weight(.semibold))
                                    .frame(
                                        maxWidth: .infinity,
                                        alignment: .leading
                                    )
                            }
                            .padding(14)
                            .background(
                                RoundedRectangle(
                                    cornerRadius: 16,
                                    style: .continuous
                                )
                                .fill(Color.orbitSurface)
                            )
                                                    } else {
                            Text(message)
                                .font(.subheadline)
                                .foregroundStyle(
                                    appModel.connectionState ==
                                        .unavailable
                                    ? Color.primary
                                    : Color.secondary
                                )
                                .multilineTextAlignment(.center)
                                .lineLimit(
                                    appModel.connectionState == .unavailable ||
                                    dynamicTypeSize.isAccessibilitySize
                                    ? nil
                                    : 4
                                )
                                .frame(maxWidth: .infinity)
                        }

                        if appModel.connectionState == .unavailable {
                            VStack(spacing: 8) {
                                Button {
                                    appModel.connectFromUserAction()
                                } label: {
                                    Label(
                                        appModel
                                            .reconnectButtonTitle,
                                        systemImage: "tv"
                                    )
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(Color.orbitAccent)
                                .frame(
                                    maxWidth: .infinity,
                                    minHeight: 44
                                )

                                HStack(spacing: 16) {
                                    Button("Find TV Again") {
                                        showFindTV = true
                                    }

                                    if appModel.localNetworkAccessLikelyDenied {
                                        Button("iPhone Settings") {
                                            if let url = URL(
                                                string:
                                                    UIApplication.openSettingsURLString
                                            ) {
                                                UIApplication.shared.open(url)
                                            }
                                        }
                                    }
                                }
                                .font(.subheadline.weight(.semibold))
                                .buttonStyle(.plain)
                                .frame(minHeight: OrbitDesign.minimumTouchTarget)
                            }
                        }
                    }
                    .transition(.opacity)
                }
    }

    @ViewBuilder
    private var powerAndInputControls: some View {
                HStack {
                    if appModel.currentCapabilities.contains(.power) {
                        RoundRemoteButton(
                            systemName: "power",
                            destructivePower: true
                        ) {
                            appModel.send(.power)
                        }
                    }

                    Spacer()

                    if appModel.currentCapabilities.contains(.inputSelection) &&
                        shouldShowInput {
                        Button {
                            appsInputsInitialSelection = 1
                            showAppsInputs = true
                        } label: {
                            Text("Input")
                                .font(.subheadline.weight(.semibold))
                                .frame(
                                    minWidth: 72,
                                    minHeight: 46
                                )
                                .padding(
                                    .horizontal,
                                    dynamicTypeSize.isAccessibilitySize
                                    ? 8
                                    : 0
                                )
                                .background(
                                    Capsule()
                                        .fill(Color.orbitSurface)
                                )
                        .orbitShadow(.control)
                        }
                        .buttonStyle(OrbitPressStyle(cornerRadius: 23))
                        .foregroundStyle(.primary)
                    }
                }
    }

    @ViewBuilder
    private var modePicker: some View {
                if appModel.currentCapabilities.contains(.touchpad) {
                    Picker("Remote mode", selection: $mode) {
                        ForEach(RemoteControlMode.allCases, id: \.self) {
                            Text($0.title).tag($0)
                        }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: mode) { _, newValue in
                        guard appModel.purchases.isPremium else {
                            guard newValue != .dpad else { return }
                            mode = .dpad
                            proFeatureHeadline = "Swipe with your touchpad"
                            showFeaturePro = true
                            return
                        }

                        Haptics.shared.selection()
                        appModel.customization.setDefaultMode(newValue)
                    }
                }
    }

    private func navigationPad(size dpadSize: CGFloat) -> some View {
                Group {
                    if mode == .touchpad &&
                        appModel.currentCapabilities.contains(.touchpad) {
                        TouchpadView(
                            onCommand: {
                                appModel.send($0)
                            }
                        )
                    } else {
                        DPadView(
                            onCommand: {
                                command,
                                isRepeat in

                                appModel.send(
                                    command,
                                    isRepeat: isRepeat
                                )
                            },
                            onHold: holdHandler
                        )
                    }
                }
                .frame(width: dpadSize, height: dpadSize)
                .transition(.opacity)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: mode)
    }

    private func secondaryControls(spacing verticalSpacing: CGFloat) -> some View {
                VStack(
                    spacing: verticalSpacing
                ) {
                    HStack(spacing: 14) {
                    Button {
                        appModel.send(.back)
                    } label: {
                        Label("Back", systemImage: "arrow.uturn.backward")
                            .frame(maxWidth: .infinity)
                            .frame(minHeight: 46)
                            .background(
                                Capsule()
                                    .fill(Color.orbitSurface)
                            )
                        .orbitShadow(.control)
                    }

                    Button {
                        appModel.send(.home)
                    } label: {
                        Label("Home", systemImage: "house.fill")
                            .frame(maxWidth: .infinity)
                            .frame(minHeight: 46)
                            .background(
                                Capsule()
                                    .fill(Color.orbitSurface)
                            )
                        .orbitShadow(.control)
                    }
                }
                .buttonStyle(OrbitPressStyle(cornerRadius: 23))
                .foregroundStyle(.primary)

                if appModel.currentCapabilities.contains(.volume) ||
                    appModel.currentCapabilities.contains(.mute) {
                    VolumePill(
                        onCommand: {
                            command,
                            isRepeat in

                            appModel.send(
                                command,
                                isRepeat: isRepeat
                            )
                        },
                        onHold: holdHandler,
                        volume: appModel.liveTVState.volume,
                        muted: appModel.liveTVState.muted
                    )
                }

                if appModel.currentCapabilities.contains(.playback) &&
                    shouldShowPlayback {
                    PlaybackRow(
                        onCommand: {
                            appModel.send($0)
                        }
                    )
                }

                if (appModel.currentCapabilities.contains(.keyboard) && shouldShowKeyboard) ||
                    (appModel.currentCapabilities.contains(.appLaunching) && shouldShowApps) {
                    HStack(spacing: 12) {
                        if appModel.currentCapabilities.contains(.keyboard) &&
                            shouldShowKeyboard {
                            Button {
                                if appModel.purchases.isPremium {
                                    showKeyboard = true
                                } else {
                                    proFeatureHeadline = "Type with your iPhone keyboard"
                                    showFeaturePro = true
                                }
                            } label: {
                                Label("Keyboard", systemImage: "keyboard")
                                    .frame(maxWidth: .infinity)
                                    .frame(minHeight: OrbitDesign.minimumTouchTarget)
                            }
                        }

                        if appModel.currentCapabilities.contains(.appLaunching) &&
                            shouldShowApps {
                            Button {
                                if appModel.purchases.isPremium {
                                    appsInputsInitialSelection = 0
                                    showAppsInputs = true
                                } else {
                                    proFeatureHeadline = "Open your apps & inputs"
                                    showFeaturePro = true
                                }
                            } label: {
                                Label("Apps", systemImage: "square.grid.2x2")
                                    .frame(maxWidth: .infinity)
                                    .frame(minHeight: OrbitDesign.minimumTouchTarget)
                            }
                        }
                    }
                    .font(.subheadline.weight(.semibold))
                    .background(
                        Capsule()
                            .fill(Color.orbitSurface)
                    )
                        .orbitShadow(.control)
                    .clipShape(Capsule())
                    .buttonStyle(OrbitPressStyle())
                    .foregroundStyle(.primary)
                }
                }
    }

    private var holdHandler: ((RemoteCommand, UUID, Bool) -> Void)? {
        guard appModel.supportsNativeRemoteHold else { return nil }
        return { command, token, pressed in appModel.nativeHold(command, token: token, pressed: pressed) }
    }

    private var remoteViewport: some View {
        GeometryReader { proxy in
            let isCompactHeight =
                proxy.size.height < 720

            let heightProgress = min(
                max(
                    (proxy.size.height - 720) / 220,
                    0
                ),
                1
            )

            let dpadSize = min(
                proxy.size.width *
                    (0.58 + 0.04 * heightProgress),
                isCompactHeight
                ? 176
                : 224 + 28 * heightProgress
            )

            let verticalSpacing: CGFloat =
                isCompactHeight ? 8 : 12

            let fillsAvailableHeight =
                !dynamicTypeSize.isAccessibilitySize &&
                appModel.connectionState == .connected

            ScrollView(.vertical) {
                VStack(spacing: 0) {
                    header
                        .overlay(alignment: .bottom) {
                            RemoteCommandActivity()
                                .offset(y: 5)
                                .allowsHitTesting(false)
                        }

                    if showTrialBanner {
                        trialBanner
                            .padding(.top, 8)
                            .offset(y: trialBannerInPosition ? 0 : -64)
                            .opacity(trialBannerInPosition ? 1 : 0)
                            .onAppear {
                                guard !trialBannerInPosition, !reduceMotion else {
                                    trialBannerInPosition = true
                                    return
                                }
                                withAnimation(
                                    .spring(response: 0.45, dampingFraction: 0.75)
                                ) {
                                    trialBannerInPosition = true
                                }
                            }
                    }

                    Spacer(
                        minLength: verticalSpacing
                    )

                    connectionNotice

                Spacer(
                    minLength: verticalSpacing
                )

                powerAndInputControls

                Spacer(
                    minLength: verticalSpacing
                )

                modePicker

                Spacer(
                    minLength: verticalSpacing
                )

                navigationPad(size: dpadSize)

                Spacer(
                    minLength: verticalSpacing
                )

                secondaryControls(spacing: verticalSpacing)
            }
                .padding(.horizontal, 22)
                .padding(.top, isCompactHeight ? 4 : 8)
                .padding(
                    .bottom,
                    dynamicTypeSize.isAccessibilitySize
                    ? 24
                    : (isCompactHeight ? 8 : 14)
                )
                .frame(
                    maxWidth: .infinity
                )
                .modifier(
                    RemoteViewportHeightModifier(
                        fillsAvailableHeight:
                            fillsAvailableHeight,
                        availableHeight:
                            proxy.size.height
                    )
                )
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(
                .basedOnSize
            )
        }
    }

    var body: some View {
        remoteViewport
        .background(Color.orbitBackground.ignoresSafeArea())
        .overlay(alignment: .bottom) {
            if controlErrorToastText != nil {
                controlErrorToast
                    .padding(.horizontal, 22)
                    .padding(.bottom, 10)
            } else {
                forgetUndoSnackbar
                    .padding(.horizontal, 22)
                    .padding(.bottom, 10)
            }
        }
        .animation(
            reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.85),
            value: appModel.pendingForgetUndo
        )
        .animation(
            reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.85),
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
        .task(id: appModel.pendingForgetUndo?.deviceID) {
            guard appModel.pendingForgetUndo != nil else { return }

            try? await Task.sleep(for: .seconds(6))

            guard !Task.isCancelled else { return }

            appModel.expireForgetUndo()
        }
        .sheet(isPresented: $showMore) {
            MoreMenuSheet()
        }
        .sheet(isPresented: $showKeyboard) {
            KeyboardSheet()
        }
        .sheet(isPresented: $showAppsInputs) {
            AppsInputsView(initialSelection: appsInputsInitialSelection)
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
            PremiumView(featureHeadline: proFeatureHeadline)
        }
        .sheet(isPresented: $showTrialUpgrade) {
            // From the trial banner: Yearly preselected, weekly hidden —
            // an upgrade, not a second purchase.
            PremiumView(hideWeekly: true)
        }
        .onChange(of: appModel.connectionState) { _, state in
            // One-time paywall after the first successful pairing —
            // the remote works first, then Orbit Pro is offered.
            guard state == .connected,
                  !appModel.purchases.isPremium,
                  !UserDefaults.standard.bool(
                    forKey: AppSettings.Keys.postPairingPaywallShown
                  ) else {
                return
            }

            UserDefaults.standard.set(
                true,
                forKey: AppSettings.Keys.postPairingPaywallShown
            )
            proFeatureHeadline = nil
            showFeaturePro = true
        }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = keepScreenAwake
            mode = preferredMode
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            appModel.releaseAllNativeHolds()
            dismissControlErrorToast()
        }
        .onChange(of: appModel.currentDevice?.id) { _, _ in
            appModel.releaseAllNativeHolds()
            dismissControlErrorToast()
        }
        .onChange(of: appModel.purchases.isPremium) { _, premium in
            if !premium { mode = .dpad }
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

    private var header: some View {
        HStack(spacing: 10) {
            Button {
                showDevices = true
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "tv")
                        .font(
                            .system(
                                size: 15,
                                weight: .semibold
                            )
                        )
                        .frame(
                            width: 38,
                            height: 38
                        )
                        .background(
                            Circle()
                                .fill(Color.orbitSurface)
                        )
                        .orbitShadow(.control)

                    VStack(
                        alignment: .leading,
                        spacing: 3
                    ) {
                        HStack(spacing: 5) {
                            Text(
                                appModel.currentDevice?
                                    .name
                                ?? "TV"
                            )
                            .font(.headline)
                            .lineLimit(
                                dynamicTypeSize
                                    .isAccessibilitySize
                                ? 2
                                : 1
                            )

                            Image(
                                systemName:
                                    "chevron.down"
                            )
                            .font(
                                .caption2.weight(
                                    .semibold
                                )
                            )
                            .foregroundStyle(
                                .secondary
                            )
                        }

                        Button {
                            if appModel.connectionState == .connected {
                                showDevices = true
                            } else {
                                Haptics.shared.tap()
                                appModel.connectFromUserAction()
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(
                                        appModel
                                            .connectionState ==
                                            .connected
                                        ? Color.orbitSuccess
                                        : Color.secondary
                                            .opacity(0.35)
                                    )
                                    .frame(
                                        width: 6,
                                        height: 6
                                    )

                                Text(
                                    appModel.connectionState ==
                                        .connected
                                    ? "Connected to \(appModel.currentDevice?.name ?? "TV")"
                                    : appModel
                                        .connectionState
                                        .label
                                )
                                .font(.caption)
                                .foregroundStyle(
                                    .secondary
                                )
                                .lineLimit(
                                    dynamicTypeSize
                                        .isAccessibilitySize
                                    ? 2
                                    : 1
                                )
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(
                            appModel.connectionState == .connected
                            ? "Connected"
                            : "Not connected. Reconnect"
                        )
                        .accessibilityHint(
                            appModel.connectionState == .connected
                            ? "Shows your saved TVs and rooms."
                            : "Tries to reconnect now."
                        )
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(
                OrbitPressStyle(
                    cornerRadius: 19
                )
            )
            .foregroundStyle(.primary)
            .accessibilityLabel(
                "Switch TV"
            )
            .accessibilityValue(
                appModel.currentDevice?.name
                ?? "Current TV"
            )
            .accessibilityHint(
                "Shows your saved TVs and rooms."
            )

            Spacer(minLength: 8)

            Button {
                showMore = true
            } label: {
                Image(systemName: "gearshape")
                    .font(.headline)
                    .frame(
                        width: 44,
                        height: 44
                    )
                    .background(
                        Circle()
                            .fill(Color.orbitSurface)
                    )
                        .orbitShadow(.control)
            }
            .buttonStyle(
                OrbitPressStyle()
            )
            .foregroundStyle(.primary)
            .accessibilityLabel("Menu")
        }
    }
}

struct TVPairingSheet: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.dismiss) private var dismiss

    @State private var code = ""
    @State private var isSubmitting = false
    @State private var submitTask: Task<Void, Never>?
    @State private var errorMessage: String?
    @FocusState private var codeFocused: Bool

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                VStack(spacing: 8) {
                    Image(systemName: "tv")
                        .font(.system(size: 34, weight: .medium))
                        .frame(width: 68, height: 68)
                        .background(
                            Circle()
                                .fill(Color.orbitSurface)
                        )
                        .orbitShadow(.panel)

                    Text("Pair with your TV")
                        .font(.title2.bold())

                    Text(pairingMessage)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 10)
                }

                if case .pin(
                    let length,
                    _
                ) = appModel.pairingRequirement {
                    TextField(
                        String(
                            repeating: "•",
                            count: length ?? 6
                        ),
                        text: $code
                    )
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .keyboardType(.asciiCapable)
                    .font(
                        .system(
                            size: 26,
                            weight: .semibold,
                            design: .monospaced
                        )
                    )
                    .multilineTextAlignment(.center)
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 16)
                    .frame(minHeight: 56)
                    .orbitRaisedPanel(
                        cornerRadius: 16
                    )
                    .focused($codeFocused)
                    .onChange(of: code) { _, newValue in
                        let filtered = TVPairingCode.normalized(
                            newValue,
                            length: length ?? 6,
                            decimalOnly: [.fireTV, .vizio].contains(appModel.currentDevice?.platform ?? .unknown)
                        )

                        if filtered != code {
                            code = filtered
                        }
                    }
                }

                if let errorMessage {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                Button(primaryButtonTitle) {
                    submit()
                }
                .buttonStyle(OrbitPrimaryButtonStyle())
                .disabled(!canSubmit || isSubmitting)
                .overlay {
                    if isSubmitting {
                        ProgressView()
                            .tint(
                                Color(uiColor: .systemBackground)
                            )
                    }
                }

                Spacer(minLength: 0)
            }
            .padding(22)
            .background(
                Color.orbitBackground
                    .ignoresSafeArea()
            )
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(
                    placement: .cancellationAction
                ) {
                    Button("Cancel") {
                        submitTask?.cancel()
                        appModel.cancelPairing()
                        dismiss()
                    }
                }
            }
            .task {
                if case .pin = appModel.pairingRequirement {
                    try? await Task.sleep(
                        nanoseconds: 250_000_000
                    )
                    guard !Task.isCancelled else { return }
                    codeFocused = true
                }
            }
        }
        .presentationDetents([.medium, .large])
        .interactiveDismissDisabled(isSubmitting)
        .onDisappear { submitTask?.cancel() }
    }

    private var pairingMessage: String {
        switch appModel.pairingRequirement {
        case .none:
            return "Orbit is connected."

        case .confirmation(let message):
            return message ??
                "Approve Orbit on your TV to continue."

        case .pin(_, let message):
            return message ??
                "Enter the code shown on your TV."
        }
    }

    private var primaryButtonTitle: String {
        switch appModel.pairingRequirement {
        case .confirmation:
            return "I Approved It"
        case .pin:
            return "Pair"
        case .none:
            return "Done"
        }
    }

    private var canSubmit: Bool {
        switch appModel.pairingRequirement {
        case .none:
            return false

        case .confirmation:
            return true

        case .pin(let length, _):
            return code.count == (length ?? 6)
        }
    }

    private func submit() {
        guard !isSubmitting else { return }
        let response: TVPairingResponse

        switch appModel.pairingRequirement {
        case .none:
            dismiss()
            return

        case .confirmation:
            response = .confirmed

        case .pin:
            response = .pin(code)
        }

        isSubmitting = true
        errorMessage = nil

        submitTask = Task {
            let success = await appModel.submitPairing(
                response
            )

            guard !Task.isCancelled else { return }
            isSubmitting = false
            submitTask = nil

            if success {
                Haptics.shared.selection()
                dismiss()
            } else {
                errorMessage =
                    appModel.lastControlError ??
                    "Pairing failed. Check the TV and try again."
            }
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
            defer {
                isSending = false
                sendTask = nil
            }
            do {
                try await appModel.send(text: value)
                guard !Task.isCancelled else { return }
                if text == value { text = "" }
                Haptics.shared.tap()
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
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
    @State private var completedRequest: CatalogRequest?
    @State private var reloadRevision = 0
    @State private var actionTask: Task<Void, Never>?
    @State private var actionError: String?
    @State private var showPro = false

    private struct CatalogRequest: Equatable {
        let deviceID: String?
        let state: TVConnectionState
        let section: Int
        let supported: Bool
        let revision: Int
    }

    private var request: CatalogRequest {
        CatalogRequest(
            deviceID: currentDeviceID,
            state: appModel.connectionState,
            section: selection,
            supported: appModel.currentCapabilities.contains(
                selection == 0 ? .appLaunching : .inputSelection
            ),
            revision: reloadRevision
        )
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
                    Text(actionError)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 20)
                }

                if completedRequest != request {
                    ProgressView()
                        .frame(maxHeight: .infinity)
                } else if selection == 0 {
                    if !request.supported || apps.isEmpty {
                        emptyState(
                            title: "No apps available",
                            message:
                                "Make sure the TV is connected, then try again."
                        )
                    } else {
                        if appModel.currentCapabilities.contains(.appShortcuts) {
                            Text("Shortcuts open supported links on your TV. Installed apps and launch success can’t be checked.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 20)
                        }
                        appsList
                    }
                } else {
                    if !request.supported || inputs.isEmpty {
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
            .tint(Color.orbitAccent)
        }
        .frame(maxHeight: .infinity)
    }

    @MainActor
    private func reload(_ captured: CatalogRequest) async {
        guard captured.supported, captured.state == .connected else {
            guard !Task.isCancelled, captured == request else { return }
            apps = []
            inputs = []
            completedRequest = captured
            return
        }

        if captured.section == 0 {
            let loaded = await appModel.apps()
            guard !Task.isCancelled, captured == request else { return }
            apps = loaded
        } else {
            let loaded = await appModel.inputs()
            guard !Task.isCancelled, captured == request else { return }
            inputs = loaded
        }
        completedRequest = captured
    }

    private func perform(_ operation: @escaping @MainActor () async -> Bool) {
        guard actionTask == nil else { return }
        let capturedDevice = currentDeviceID
        actionError = nil
        actionTask = Task {
            defer { actionTask = nil }
            let succeeded = await operation()
            guard !Task.isCancelled, capturedDevice == currentDeviceID else { return }
            if succeeded {
                Haptics.shared.tap()
                dismiss()
            } else {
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
                                await appModel.launch(TVApp(id: favorite.targetID, name: favorite.name))
                            }
                        } label: {
                            Label(favorite.name, systemImage: "star.fill")
                        }
                        .foregroundStyle(.primary)
                    }
                }
            }

            Section(appModel.currentCapabilities.contains(.appShortcuts) ? "App shortcuts" : (favoriteApps.isEmpty ? "Apps" : "All Apps")) {
                ForEach(apps) { app in
                    HStack(spacing: 12) {
                        Button(app.name) {
                            perform { await appModel.launch(app) }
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
                                    Haptics.shared.selection()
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
                                await appModel.select(TVInput(id: favorite.targetID, name: favorite.name))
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
                            perform { await appModel.select(input) }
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
                                    Haptics.shared.selection()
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

struct MoreMenuSheet: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.dismiss) private var dismiss

    @State private var showDevices = false
    @State private var showSettings = false
    @State private var rename = ""
    @State private var showRename = false
    @State private var showForgetConfirmation = false
    @State private var showForgetPairingConfirmation = false
    @State private var showClearRecentConfirmation = false
    @State private var renameDevice: TVDevice?
    @State private var renameDeviceName = ""
    @State private var showRecentRename = false
    @State private var reachability: [String: Bool] = [:]
    @State private var recentForgetTarget: TVDevice?
    @State private var showRecentForgetConfirmation = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        appModel.connectFromUserAction()
                        dismiss()
                    } label: {
                        Label(
                            appModel.reconnectButtonTitle,
                            systemImage: "arrow.clockwise"
                        )
                    }

                    Button {
                        showDevices = true
                    } label: {
                        Label("Switch TV", systemImage: "tv")
                    }

                    Button {
                        rename = appModel.currentDevice?.name ?? ""
                        showRename = true
                    } label: {
                        Label("Rename TV", systemImage: "pencil")
                    }

                    Button {
                        showSettings = true
                    } label: {
                        Label("Settings", systemImage: "gearshape")
                    }
                }

                if !appModel.recentPairedDevices.isEmpty {
                    Section("Recent TVs") {
                        Picker(
                            "Sort Recent TVs",
                            selection: recentSortBinding
                        ) {
                            Text("Recent")
                                .tag(RecentSortOrder.recent)

                            Text("A–Z")
                                .tag(RecentSortOrder.alphabetical)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()

                        ForEach(
                            appModel.recentPairedDevices,
                            id: \.id
                        ) { device in
                            recentRow(for: device)
                                .swipeActions(
                                    edge: .leading,
                                    allowsFullSwipe: true
                                ) {
                                    // A pinned row swipes away its pin —
                                    // it drops back into the recent list
                                    // below; the connection is untouched.
                                    if appModel.isPinned(device.id) {
                                        Button {
                                            withAnimation(
                                                .spring(
                                                    response: 0.35,
                                                    dampingFraction: 0.8
                                                )
                                            ) {
                                                appModel.togglePin(
                                                    for: device.id
                                                )
                                            }
                                        } label: {
                                            Label(
                                                "Unpin",
                                                systemImage: "pin.slash"
                                            )
                                        }
                                        .tint(Color.orbitAccent)
                                    }
                                }
                                .swipeActions(
                                    edge: .trailing,
                                    allowsFullSwipe: false
                                ) {
                                    Button(role: .destructive) {
                                        recentForgetTarget = device
                                        showRecentForgetConfirmation = true
                                    } label: {
                                        Label(
                                            "Forget",
                                            systemImage: "trash"
                                        )
                                    }
                                }
                        }
                        .onMove { source, destination in
                            appModel.reorderRecentDevices(
                                from: source,
                                to: destination
                            )
                        }
                        .moveDisabled(
                            appModel.recentSortOrder != .recent
                        )

                        Button {
                            showClearRecentConfirmation = true
                        } label: {
                            Label(
                                "Clear Recent TVs",
                                systemImage: "trash"
                            )
                        }
                    }
                }

                Section {
                    if let lastPaired = appModel.lastPairedDevice {
                        Button {
                            showForgetPairingConfirmation = true
                        } label: {
                            Label(
                                "Forget \(lastPaired.name)",
                                systemImage: "tv"
                            )
                        }
                    }

                    Button {
                        showForgetConfirmation = true
                    } label: {
                        Label("Forget This TV", systemImage: "trash")
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.orbitBackground)
            .foregroundStyle(.primary)
            .navigationTitle(appModel.currentDevice?.name ?? "TV")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
            .sheet(isPresented: $showDevices) {
                DevicesView()
            }
            .sheet(isPresented: $showSettings) {
                SettingsView()
            }
            .alert("Rename TV", isPresented: $showRename) {
                TextField("TV name", text: $rename)
                Button("Cancel", role: .cancel) {}

                Button("Save") {
                    guard let device =
                            appModel.currentDevice else {
                        return
                    }

                    let trimmed =
                        rename.trimmingCharacters(
                            in: .whitespacesAndNewlines
                        )

                    guard !trimmed.isEmpty else {
                        return
                    }

                    appModel.deviceStore.rename(
                        device,
                        to: trimmed
                    )
                }
                .disabled(
                    rename.trimmingCharacters(
                        in: .whitespacesAndNewlines
                    ).isEmpty
                )
            }
            .alert("Rename TV", isPresented: $showRecentRename) {
                TextField("TV name", text: $renameDeviceName)
                Button("Cancel", role: .cancel) {
                    renameDevice = nil
                }

                Button("Save") {
                    defer { renameDevice = nil }

                    guard let device = renameDevice else {
                        return
                    }

                    let trimmed =
                        renameDeviceName.trimmingCharacters(
                            in: .whitespacesAndNewlines
                        )

                    guard !trimmed.isEmpty else {
                        return
                    }

                    appModel.deviceStore.rename(
                        device,
                        to: trimmed
                    )
                }
                .disabled(
                    renameDeviceName.trimmingCharacters(
                        in: .whitespacesAndNewlines
                    ).isEmpty
                )
            }
            .confirmationDialog(
                "Clear recent TVs?",
                isPresented: $showClearRecentConfirmation,
                titleVisibility: .visible
            ) {
                Button("Clear Recent TVs", role: .destructive) {
                    appModel.clearRecentPairedDevices()
                }

                Button("Cancel", role: .cancel) {}
            } message: {
                Text(
                    "Orbit stops suggesting these TVs in the menu. Your saved TVs are not removed."
                )
            }
            .confirmationDialog(
                "Forget \(appModel.lastPairedDevice?.name ?? "this TV")?",
                isPresented: $showForgetPairingConfirmation,
                titleVisibility: .visible
            ) {
                Button("Forget TV", role: .destructive) {
                    appModel.forgetLastPairedDevice()
                    dismiss()
                }

                Button("Cancel", role: .cancel) {}
            } message: {
                Text(
                    "Orbit disconnects from this TV and stops reconnecting to it automatically. It stays in your saved TVs."
                )
            }
            .confirmationDialog(
                "Forget this TV?",
                isPresented: $showForgetConfirmation,
                titleVisibility: .visible
            ) {
                Button("Forget TV", role: .destructive) {
                    appModel.forgetCurrentDevice()
                    dismiss()
                }

                Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog(
                "Forget \(recentForgetTarget?.name ?? "this TV")?",
                isPresented: $showRecentForgetConfirmation,
                titleVisibility: .visible
            ) {
                Button("Forget TV", role: .destructive) {
                    if let target = recentForgetTarget {
                        appModel.forgetPairedDevice(target.id)
                    }
                    recentForgetTarget = nil
                }

                Button("Cancel", role: .cancel) {
                    recentForgetTarget = nil
                }
            } message: {
                Text(
                    "Orbit stops suggesting this TV in the menu. It stays in your saved TVs."
                )
            }
        }
        .onChange(of: appModel.currentDevice?.id) {
            oldValue,
            newValue in

            guard oldValue != newValue,
                  newValue != nil else {
                return
            }

            dismiss()
        }
        .presentationDetents([.medium, .large])
        .task(
            id: appModel.recentPairedDevices.map(\.id)
                .joined(separator: "|")
        ) {
            await refreshReachability()
        }
    }

    /// The TV's model line. TVDevice carries no model string, so the
    /// platform's display name ("Samsung TV", "LG webOS") is the
    /// closest model identifier Orbit has.
    private func recentModelName(for device: TVDevice) -> String {
        device.platform.displayName
    }

    /// Room and relative last-connected time under the model line, so
    /// two similarly named sets can be told apart. Omitted when this
    /// install has neither a room nor a last connection for the TV.
    private func recentMetaLine(for device: TVDevice) -> String? {
        var parts: [String] = []

        if let room = device.roomName?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !room.isEmpty {
            parts.append(room)
        }

        if let lastConnected = lastConnectedText(for: device) {
            parts.append(lastConnected)
        }

        return parts.isEmpty
            ? nil
            : parts.joined(separator: " · ")
    }

    /// A recent-TV row: tap to reconnect, pin button to keep the TV at
    /// the top, long-press the name area to rename it, and — while a
    /// pin — drag to reorder the top group (Recent mode only; a drag
    /// wins over the rename hold as soon as the finger moves). Swiping
    /// right on a pinned row unpins it, swiping left forgets it. The
    /// chip wears a status dot — green while the TV answers, gray
    /// otherwise.
    private func recentRow(for device: TVDevice) -> some View {
        let isPinned = appModel.isPinned(device.id)

        return Button {
            _ = appModel.select(device)
            dismiss()
        } label: {
            HStack(spacing: 12) {
                HStack(spacing: 12) {
                    Image(systemName: "tv")
                        .font(
                            .subheadline.weight(.semibold)
                        )
                        .frame(width: 30, height: 30)
                        .background(
                            Circle()
                                .fill(
                                    Color.orbitSurfaceRaised
                                )
                        )
                        .overlay(alignment: .bottomTrailing) {
                            Circle()
                                .fill(
                                    isReachableNow(device)
                                        ? Color.orbitSuccess
                                        : Color.secondary.opacity(0.35)
                                )
                                .frame(width: 9, height: 9)
                                .overlay(
                                    Circle()
                                        .strokeBorder(
                                            Color.orbitBackground,
                                            lineWidth: 1.5
                                        )
                                )
                                .offset(x: 2, y: 2)
                        }

                    VStack(
                        alignment: .leading,
                        spacing: 2
                    ) {
                        Text(device.name)
                            .font(
                                .subheadline.weight(.semibold)
                            )
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        Text(recentModelName(for: device))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)

                        if let meta = recentMetaLine(for: device) {
                            Text(meta)
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                    }

                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
                .onLongPressGesture(minimumDuration: 0.45) {
                    Haptics.shared.tap()
                    renameDevice = device
                    renameDeviceName = device.name
                    showRecentRename = true
                }

                Spacer(minLength: 8)

                if appModel.currentDevice?.id ==
                    device.id {
                    Image(systemName: "checkmark")
                        .font(
                            .footnote.weight(.semibold)
                        )
                        .foregroundStyle(.tint)
                }

                if !(appModel.connectionState == .connected &&
                     appModel.currentDevice?.id == device.id) {
                    Button {
                        Haptics.shared.tap()
                        _ = appModel.select(device)
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(
                                .footnote.weight(.semibold)
                            )
                            .foregroundStyle(Color.secondary)
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(
                        "Reconnect to \(device.name)"
                    )
                }

                Button {
                    withAnimation(
                        .spring(response: 0.35, dampingFraction: 0.8)
                    ) {
                        appModel.togglePin(for: device.id)
                    }
                } label: {
                    Image(
                        systemName: isPinned
                            ? "pin.fill"
                            : "pin"
                    )
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(
                        isPinned
                            ? Color.orbitAccent
                            : Color.secondary
                    )
                    .symbolEffect(
                        .bounce,
                        options: .nonRepeating,
                        value: isPinned
                    )
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(
                    isPinned
                        ? "Unpin \(device.name)"
                        : "Pin \(device.name)"
                )
            }
            .contentShape(Rectangle())
        }
    }

    /// Relative time since the TV's last successful connection, or nil
    /// when this Orbit install never connected to it.
    private func lastConnectedText(
        for device: TVDevice
    ) -> String? {
        guard let lastConnected = appModel.lastConnectedDate(
            for: device.id
        ) else {
            return nil
        }

        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full

        return "Connected " + formatter.localizedString(
            for: lastConnected,
            relativeTo: .now
        )
    }

    /// Binding for the Recent TVs sort control — routes changes
    /// through the model so the choice persists and switches give
    /// haptics.
    private var recentSortBinding: Binding<RecentSortOrder> {
        Binding(
            get: { appModel.recentSortOrder },
            set: { appModel.setRecentSortOrder($0) }
        )
    }

    /// One bounded TCP probe per recent TV — powers the status dots.
    /// The connected TV is trivially reachable without probing, and a
    /// TV with no control port can never answer.
    private func refreshReachability() async {
        let devices = appModel.recentPairedDevices

        guard !devices.isEmpty else { return }

        await withTaskGroup(of: (String, Bool).self) { group in
            for device in devices {
                if appModel.currentDevice?.id == device.id,
                   appModel.connectionState == .connected {
                    reachability[device.id] = true
                    continue
                }

                guard let port = device.port, port > 0 else {
                    reachability[device.id] = false
                    continue
                }

                group.addTask {
                    (
                        device.id,
                        await TVReachabilityProbe.isReachable(
                            host: device.host,
                            port: port
                        )
                    )
                }
            }

            for await (deviceID, reachable) in group {
                guard !Task.isCancelled else {
                    group.cancelAll()
                    return
                }
                reachability[deviceID] = reachable
            }
        }
    }

    /// Whether the status dot should show green for this TV right
    /// now: it is the connected session's TV, or the probe just
    /// reached it.
    private func isReachableNow(_ device: TVDevice) -> Bool {
        if appModel.currentDevice?.id == device.id,
           appModel.connectionState == .connected {
            return true
        }

        return reachability[device.id] ?? false
    }
}

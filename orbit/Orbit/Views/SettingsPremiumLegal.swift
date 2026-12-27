import SwiftUI
import StoreKit
import UIKit

struct SettingsView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.dismiss) private var dismiss

    @AppStorage(AppSettings.Keys.hapticsEnabled) private var hapticsEnabled = true
    @AppStorage(AppSettings.Keys.keepScreenAwake) private var keepScreenAwake = true
    @AppStorage(AppSettings.Keys.darkMode) private var darkMode = false

    @State private var showPremium = false
    @State private var showYearly = false
    @State private var showManageSubscriptions = false
    /// Kept here, so an older price-loading error never shows up as if
    /// restoring had failed.
    @State private var restoreError: String?

    private var purchases: PurchaseManager { appModel.purchases }

    var body: some View {
        NavigationStack {
            OrbitPage {
                SettingsPlanCard(
                    purchases: purchases,
                    onSeePro: { showPremium = true },
                    onSeeYearly: { showYearly = true },
                    onManage: { showManageSubscriptions = true }
                )

                underPlan

                preferences

                about
                    .padding(.top, 12)

                Text("Orbit \(AppVersion.text)")
                    .font(.footnote)
                    .foregroundStyle(Color.orbitSecondary)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 12)
            }
            .navigationTitle("Settings")
            .toolbar {
                OrbitBarItem(placement: .topBarLeading) {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .accessibilityLabel("Close")
                }
            }
            .sheet(isPresented: $showPremium) {
                PremiumView()
            }
            .sheet(isPresented: $showYearly) {
                PremiumView(hideWeekly: true)
            }
            .manageSubscriptionsSheet(isPresented: $showManageSubscriptions)
            .task(id: showManageSubscriptions) {
                // Also after Apple's sheet closes: it may have canceled.
                guard !showManageSubscriptions else { return }
                await purchases.refreshEntitlements()
            }
        }
        .tint(.primary)
    }

    // MARK: Plan

    @ViewBuilder
    private var underPlan: some View {
        if !purchases.isPremium {
            Button("Restore Purchases", action: restore)
                .buttonStyle(QuietButtonStyle())
                .disabled(purchases.isPurchasing)

            if let restoreError {
                OrbitErrorText(restoreError, font: .footnote)
                    .padding(.top, -8)
                    .padding(.bottom, 12)
            }
        } else if purchases.isInWeeklyTrial {
            Button("Manage Subscription") {
                showManageSubscriptions = true
            }
            .buttonStyle(QuietButtonStyle())
        } else {
            Color.clear.frame(height: 12)
        }
    }

    private func restore() {
        restoreError = nil

        Task {
            await purchases.restore()

            if purchases.isPremium {
                appModel.resumePendingProSelection()
                dismiss()
            } else if let error = purchases.errorMessage {
                restoreError = error
                UIAccessibility.post(notification: .announcement, argument: error)
            }
        }
    }

    // MARK: Groups

    private var preferences: some View {
        OrbitGroup {
            customizeRow

            OrbitRowDivider()

            OrbitToggleRow(
                icon: "iphone.radiowaves.left.and.right",
                title: "Haptic Feedback",
                detail: "A small tap when you press",
                isOn: $hapticsEnabled
            )

            OrbitRowDivider()

            OrbitToggleRow(
                icon: "sun.max",
                title: "Keep Screen Awake",
                detail: "While the remote is open",
                isOn: $keepScreenAwake
            )

            OrbitRowDivider()

            OrbitToggleRow(
                icon: "moon",
                title: "Dark Mode",
                detail: "When off, follows your iPhone",
                isOn: $darkMode
            )
        }
    }

    @ViewBuilder
    private var customizeRow: some View {
        let isPremium = purchases.isPremium
        let row = OrbitRow(
            icon: "slider.horizontal.3",
            title: "Customize Remote",
            detail: "Pick which keys show",
            isPro: !isPremium
        )

        if isPremium {
            NavigationLink {
                CustomRemoteView()
            } label: {
                row
            }
            .buttonStyle(OrbitRowButtonStyle())
        } else {
            Button {
                showPremium = true
            } label: {
                row
            }
            .buttonStyle(OrbitRowButtonStyle())
        }
    }

    private var about: some View {
        OrbitGroup {
            link("Help", icon: "questionmark.circle") { HelpView() }
            OrbitRowDivider()
            link("Privacy Policy", icon: "hand.raised") { PrivacyPolicyView() }
            OrbitRowDivider()
            link("Terms of Service", icon: "doc.text") { TermsOfServiceView() }
            OrbitRowDivider()
            link("Acknowledgements", icon: "shippingbox") { AcknowledgementsView() }
        }
    }

    private func link<Destination: View>(
        _ title: String,
        icon: String,
        @ViewBuilder destination: () -> Destination
    ) -> some View {
        NavigationLink(destination: destination) {
            OrbitRow(icon: icon, title: title)
        }
        .buttonStyle(OrbitRowButtonStyle())
    }
}

/// Which plan this is, and the one thing to do about it.
private struct SettingsPlanCard: View {
    let purchases: PurchaseManager
    let onSeePro: () -> Void
    let onSeeYearly: () -> Void
    let onManage: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 14) {
                OrbitMark(size: 26)
                    .frame(width: 48, height: 48)
                    .background(Circle().fill(Color.orbitBadge))

                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.title3.bold())
                    Text(detail)
                        .font(.subheadline)
                        .foregroundStyle(Color.orbitSecondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityElement(children: .combine)

            if purchases.paysBesidesLifetime {
                Text("You still have a subscription that renews. Buying Lifetime didn’t cancel it.")
                    .font(.subheadline)
                    .foregroundStyle(Color.orbitError)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            action
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .fill(Color.orbitSurface)
        )
    }

    @ViewBuilder
    private var action: some View {
        if !purchases.isPremium {
            Button("See Orbit Pro", action: onSeePro)
                .buttonStyle(OrbitPrimaryButtonStyle(height: 48))
        } else if purchases.paysBesidesLifetime {
            Button("Cancel Old Subscription", action: onManage)
                .buttonStyle(OrbitPrimaryButtonStyle(height: 48))
        } else if purchases.isInWeeklyTrial {
            Button("See Yearly", action: onSeeYearly)
                .buttonStyle(OrbitPrimaryButtonStyle(height: 48))
        } else if !purchases.hasLifetime {
            Button("Manage Subscription", action: onManage)
                .buttonStyle(OrbitSecondaryButtonStyle(height: 48))
        }
    }

    private var title: String {
        guard purchases.isPremium else { return "Orbit Free" }

        return switch purchases.activeProductID {
        case PurchaseManager.weeklyID: "Orbit Pro Weekly"
        case PurchaseManager.monthlyID: "Orbit Pro Monthly"
        case PurchaseManager.yearlyID: "Orbit Pro Yearly"
        case PurchaseManager.lifetimeID: "Orbit Pro Lifetime"
        default: "Orbit Pro"
        }
    }

    private var detail: String {
        guard purchases.isPremium else { return "One TV and the basic buttons" }

        if purchases.isInWeeklyTrial, let end = purchases.trialEndDate {
            let day = end.formatted(.dateTime.month(.abbreviated).day())
            return "Free until \(day)"
        }

        return switch purchases.activeProductID {
        case PurchaseManager.weeklyID: "Billed every week by Apple"
        case PurchaseManager.monthlyID: "Billed every month by Apple"
        case PurchaseManager.yearlyID: "Billed once a year by Apple"
        case PurchaseManager.lifetimeID:
            purchases.paysBesidesLifetime
                ? "Yours for good"
                : "Yours for good, nothing to renew"
        default: "Every feature is on"
        }
    }
}

/// A gray text button for the less common action.
struct QuietButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Color.orbitSecondary)
            .opacity(configuration.isPressed || !isEnabled ? 0.5 : 1)
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
    }
}

private enum AppVersion {
    static var text: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String ?? "—"
        return "\(version) (\(build))"
    }
}

// MARK: - Customize Remote

private struct CustomRemoteView: View {
    @Environment(AppModel.self) private var appModel

    private var store: RemoteCustomizationStore { appModel.customization }

    var body: some View {
        OrbitScreen(spacing: 0) {
            OrbitGroupTitle("Open with")

            RemoteModeBar(
                mode: store.preferences.defaultMode,
                isSwipeLocked: false
            ) { mode in
                guard mode != store.preferences.defaultMode else { return }
                store.setDefaultMode(mode)
                Haptics.shared.play(.selection)
            }

            OrbitGroupTitle("Show on the remote")

            OrbitGroup {
                OrbitToggleRow(
                    icon: "rectangle.portrait.and.arrow.right",
                    title: "Input",
                    detail: "HDMI and other sources",
                    isOn: Binding(
                        get: { store.preferences.showInput },
                        set: { store.setShowInput($0) }
                    )
                )

                OrbitRowDivider()

                OrbitToggleRow(
                    icon: "playpause",
                    title: "Playback",
                    detail: "Play, pause and rewind",
                    isOn: Binding(
                        get: { store.preferences.showPlayback },
                        set: { store.setShowPlayback($0) }
                    )
                )

                OrbitRowDivider()

                OrbitToggleRow(
                    icon: "keyboard",
                    title: "Keyboard",
                    detail: "Type on your iPhone",
                    isOn: Binding(
                        get: { store.preferences.showKeyboard },
                        set: { store.setShowKeyboard($0) }
                    )
                )

                OrbitRowDivider()

                OrbitToggleRow(
                    icon: "square.grid.2x2",
                    title: "Apps",
                    detail: "Open your TV’s apps",
                    isOn: Binding(
                        get: { store.preferences.showApps },
                        set: { store.setShowApps($0) }
                    )
                )
            }

            Text("Arrows, Home, Back and volume always stay.")
                .font(.footnote)
                .foregroundStyle(Color.orbitSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.top, 10)
        } footer: {
            Button("Reset to Default") {
                store.reset()
                Haptics.shared.play(.key)
            }
            .buttonStyle(OrbitSecondaryButtonStyle())
        }
        .navigationTitle("Customize Remote")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Help

enum OrbitSupport {
    static let email = "3762663087@qq.com"

    static var mailURL: URL {
        var parts = URLComponents()
        parts.scheme = "mailto"
        parts.path = email
        parts.queryItems = [URLQueryItem(name: "subject", value: "Orbit support")]
        return parts.url!
    }
}

private struct HelpView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.openURL) private var openURL

    @State private var openQuestion: String? = HelpQuestion.all.first?.title
    @State private var showNoMailApp = false

    var body: some View {
        OrbitPage {
            OrbitGroup {
                ForEach(HelpQuestion.all) { question in
                    if question.id != HelpQuestion.all.first?.id {
                        OrbitRowDivider(leading: 18)
                    }

                    HelpQuestionRow(
                        question: question,
                        isOpen: openQuestion == question.id
                    ) {
                        withAnimation(OrbitMotion.fade) {
                            openQuestion = openQuestion == question.id
                                ? nil
                                : question.id
                        }
                    }
                }
            }

            if let platform = appModel.currentDevice?.platform,
               let guide = FewerAdsGuide.guide(for: platform) {
                OrbitGroupTitle("Your TV")

                OrbitGroup {
                    NavigationLink {
                        FewerAdsView(guide: guide)
                    } label: {
                        OrbitRow(
                            icon: "checkmark.shield",
                            title: "Fewer Ads",
                            detail: "Turn off tracking on your TV"
                        )
                    }
                    .buttonStyle(OrbitRowButtonStyle())
                }
            }

            OrbitGroupTitle("Still stuck?")

            OrbitGroup {
                Button {
                    openURL(OrbitSupport.mailURL) { accepted in
                        showNoMailApp = !accepted
                    }
                } label: {
                    OrbitRow(
                        icon: "envelope",
                        title: "Report a Problem",
                        detail: OrbitSupport.email
                    )
                }
                .buttonStyle(OrbitRowButtonStyle())

                OrbitRowDivider()

                ShareLink(
                    item: DiagnosticReport.text(for: appModel),
                    subject: Text("Orbit diagnostics")
                ) {
                    OrbitRow(
                        icon: "square.and.arrow.up",
                        title: "Share Diagnostics",
                        detail: "No addresses, codes or typed text"
                    )
                }
                .buttonStyle(OrbitRowButtonStyle())

                OrbitRowDivider()

                NavigationLink {
                    DiagnosticReportView()
                } label: {
                    OrbitRow(
                        icon: "eye",
                        title: "See the Report",
                        detail: "Exactly what gets shared"
                    )
                }
                .buttonStyle(OrbitRowButtonStyle())
            }
        }
        .navigationTitle("Help")
        .alert("No email app is set up", isPresented: $showNoMailApp) {
            Button("Copy Address") {
                UIPasteboard.general.string = OrbitSupport.email
            }
            Button("Close", role: .cancel) {}
        } message: {
            Text("Write to \(OrbitSupport.email) from any email account.")
        }
    }
}

private struct HelpQuestion: Identifiable {
    let title: String
    let answer: String

    var id: String { title }

    static var all: [HelpQuestion] {
        #if DEBUG
        return general + [vestel]
        #else
        return general
        #endif
    }

    #if DEBUG
    /// Joins the others once Orbit can control these TVs in the App Store version.
    private static let vestel = HelpQuestion(
        title: "My Vestel-made TV ignores Orbit",
        answer: "Daewoo, JVC, Toshiba and others sell TVs made by Vestel. On the TV, open Settings and turn on Virtual Remote. It’s under Devices, Network or System.\n\nStill nothing? As a last resort, turn Virtual Remote off and unplug the TV. Hold its power button for 10 seconds, plug it back in, then turn Virtual Remote on again."
    )
    #endif

    private static let general = [
        HelpQuestion(
            title: "Orbit can’t find my TV",
            answer: "Turn the TV on and check it uses the same Wi-Fi as your iPhone. Then tap Scan Again, or Enter IP Address."
        ),
        HelpQuestion(
            title: "I didn’t allow Local Network",
            answer: "Open iPhone Settings → Orbit → Local Network and turn it on. Come back to Orbit and it searches again by itself."
        ),
        HelpQuestion(
            title: "I tapped Deny on a Samsung",
            answer: "On the TV, open Settings → General (or General & Privacy) → External Device Manager → Device Connection Manager → Device List and remove Orbit. Then return to Orbit, tap Reconnect, and choose Allow on the TV."
        ),
        HelpQuestion(
            title: "Orbit can’t turn my TV on",
            answer: "Some TVs can’t be reached while they are off. Turn the TV on with its own remote or power button. Orbit reconnects when the TV is available."
        ),
        HelpQuestion(
            title: "How do I put apps on the remote?",
            answer: "Open Apps on the remote and tap the star next to an app. Starred apps appear at the top of the remote and open with one tap. Opening apps is part of Orbit Pro."
        ),
        HelpQuestion(
            title: "Where are the number keys?",
            answer: "Tap More on the remote for numbers, channels, Menu, Guide and Info. What each one does depends on your TV, and some do nothing without a TV channel source."
        ),
        HelpQuestion(
            title: "Can I use Siri or the Action button?",
            answer: "Yes, once Orbit has connected to your TV. Say “Mute the TV with Orbit”, or pick an Orbit shortcut in Settings → Action Button → Shortcut.\n\nThe Shortcuts app has more: any remote button, inputs, and opening apps with Pro. Put several in one shortcut to run them together."
        ),
        HelpQuestion(
            title: "Where is my TV’s address?",
            answer: "Samsung: Settings → Connection or General → Network → Network Status → IP Settings.\n\nLG: Settings → Network → Wi-Fi Connection → your Wi-Fi network.\n\nGoogle TV: Settings → Network & Internet → your Wi-Fi network.\n\nMenu names can vary by model."
        ),
        HelpQuestion(
            title: "How does Orbit connect?",
            answer: "Orbit controls your TV over your own Wi-Fi, so your iPhone and TV need to be on the same network. You don’t need an account."
        )
    ]
}

private struct HelpQuestionRow: View {
    let question: HelpQuestion
    let isOpen: Bool
    let onTap: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Button(action: onTap) {
                HStack(spacing: 12) {
                    Text(question.title)
                        .font(.body.weight(.medium))
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    Image(systemName: isOpen ? "chevron.up" : "chevron.down")
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(Color.orbitSecondary)
                        .accessibilityHidden(true)
                }
                .foregroundStyle(.primary)
                .padding(.vertical, 8)
                .padding(.horizontal, 18)
                .frame(minHeight: 52)
                .contentShape(Rectangle())
            }
            .buttonStyle(OrbitRowButtonStyle())
            .accessibilityValue(isOpen ? "Open" : "Closed")

            if isOpen {
                Text(question.answer)
                    .font(.subheadline)
                    .foregroundStyle(Color.orbitSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 18)
                    .padding(.bottom, 14)
                    .transition(.opacity)
            }
        }
    }
}

private struct DiagnosticReportView: View {
    @Environment(AppModel.self) private var appModel

    var body: some View {
        OrbitPage {
            OrbitGroup {
                Text(DiagnosticReport.text(for: appModel))
                    .font(.footnote.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(18)
            }

            Text("Left out on purpose: TV addresses, device IDs, pairing codes, PINs, and anything you type on the remote.")
                .font(.footnote)
                .foregroundStyle(Color.orbitSecondary)
                .padding(.horizontal, 14)
                .padding(.top, 10)
        }
        .navigationTitle("Report")
    }
}

@MainActor
private enum DiagnosticReport {
    static func text(for appModel: AppModel) -> String {
        let platform =
            appModel.currentDevice?
                .platform.displayName
            ?? "No TV selected"

        // Without a TV the state still reads "Connecting…".
        let connection = appModel.currentDevice == nil
            ? "None"
            : appModel.connectionState.label

        let capabilities =
            appModel.currentCapabilities
                .map(\.rawValue)
                .sorted()
                .joined(separator: ", ")

        let plan: String

        switch appModel.purchases.activeProductID {
        case PurchaseManager.weeklyID:
            plan = "Pro Weekly"
        case PurchaseManager.monthlyID:
            plan = "Pro Monthly"
        case PurchaseManager.yearlyID:
            plan = "Pro Yearly"
        case PurchaseManager.lifetimeID:
            plan = "Pro Lifetime"
        default:
            plan =
                appModel.purchases.isPremium
                ? "Pro"
                : "Free"
        }

        return """
        Orbit \(AppVersion.text)
        iOS \(UIDevice.current.systemVersion)
        TV platform: \(platform)
        Connection: \(connection)
        Plan: \(plan)
        Capabilities: \(capabilities.isEmpty ? "none reported" : capabilities)
        """
    }
}

/// The locked feature that opened the paywall. It leads the screen.
enum ProFeature {
    case swipe, keyboard, apps

    var title: String {
        switch self {
        case .swipe: "Swipe to control"
        case .keyboard: "Type on your iPhone"
        case .apps: "Open your TV’s apps"
        }
    }

    var systemImage: String {
        switch self {
        case .swipe: "arrow.left.and.right"
        case .keyboard: "keyboard"
        case .apps: "square.grid.2x2"
        }
    }
}

/// The words around prices. Every amount comes from the App Store.
enum PaywallText {
    /// How much less a year of Yearly costs than 52 weeks of Weekly,
    /// rounded down so the claim is never too big.
    static func percentSaved(yearly: Decimal, weekly: Decimal) -> Int? {
        guard yearly > 0, weekly > 0 else { return nil }

        let saved = (1 - yearly / (weekly * 52)) * 100
        let percent = Int(NSDecimalNumber(decimal: saved).doubleValue)
        return percent > 0 ? percent : nil
    }

    static func trialEnding(
        _ end: Date?,
        now: Date = .now,
        calendar: Calendar = .current
    ) -> String {
        guard let end, end > now else {
            return "Your free trial is ending."
        }

        let days = calendar.dateComponents(
            [.day],
            from: calendar.startOfDay(for: now),
            to: calendar.startOfDay(for: end)
        ).day ?? 0

        switch days {
        case ...0: return "Your free trial ends today."
        case 1: return "Your free trial ends tomorrow."
        default: return "Your free trial ends in \(days) days."
        }
    }

    static func duration(_ period: Product.SubscriptionPeriod) -> String {
        // Apple reports a 7-day trial as one week, so count both in days.
        let (value, unit): (Int, String) = switch period.unit {
        case .day: (period.value, "day")
        case .week: (period.value * 7, "day")
        case .month: (period.value, "month")
        case .year: (period.value, "year")
        @unknown default: (period.value, "day")
        }

        return "\(value) \(unit)\(value == 1 ? "" : "s")"
    }

    static func end(
        of period: Product.SubscriptionPeriod,
        from start: Date = .now
    ) -> Date? {
        let component: Calendar.Component = switch period.unit {
        case .day: .day
        case .week: .weekOfYear
        case .month: .month
        case .year: .year
        @unknown default: .day
        }

        return Calendar.current.date(
            byAdding: component,
            value: period.value,
            to: start
        )
    }
}

struct PremiumView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// The locked feature that led here, or nil for the general screen.
    var feature: ProFeature?

    /// Set from the trial banner's "Switch to Yearly" button: hides the
    /// weekly row so the choice is Yearly (preselected) or Lifetime —
    /// an upgrade in the same subscription group, not a second purchase.
    var hideWeekly = false

    @State private var selectedID = PurchaseManager.yearlyID
    @State private var weeklyTrial: Product.SubscriptionPeriod?
    @State private var showReplaceConfirmation = false
    @State private var showLifetimeCelebration = false
    @State private var showUpgradeConfirmation = false

    private var purchases: PurchaseManager { appModel.purchases }
    private var isSmall: Bool { OrbitLayout.isSmallPhone }

    /// The TV a Free user tried to add, when that is why they are here.
    private var secondTVName: String? {
        guard feature == nil, !hideWeekly, !purchases.isPremium else {
            return nil
        }
        return appModel.pendingProCandidateName
    }

    private var planIDs: [String] {
        PurchaseManager.paywallPlanIDs.filter { id in
            if hideWeekly, id == PurchaseManager.weeklyID { return false }
            // Once prices are in, a plan the App Store left out is hidden.
            return purchases.products.isEmpty || purchases.product(id: id) != nil
        }
    }

    private var currentID: String {
        planIDs.contains(selectedID) ? selectedID : planIDs.first ?? selectedID
    }

    private var isWaitingForApproval: Bool {
        purchases.pendingProductID == currentID
    }

    var body: some View {
        NavigationStack {
            let gap: CGFloat = isSmall ? 8 : 16

            OrbitScreen(spacing: 0, fillsHeight: true) {
                hero
                Spacer(minLength: gap)
                featureList
                Spacer(minLength: gap)

                if purchases.products.isEmpty, purchases.productsUnavailable {
                    pricesUnavailable
                    Spacer(minLength: gap)
                } else {
                    planList
                }
            } footer: {
                footer
            }
            .overlay(alignment: .topLeading) {
                closeButton
            }
            .toolbar(.hidden, for: .navigationBar)
            .confirmationDialog(
                "Replace your current Free TV?",
                isPresented: $showReplaceConfirmation,
                titleVisibility: .visible
            ) {
                Button("Replace TV", role: .destructive) {
                    if appModel.replaceFreeTVWithPendingCandidate() {
                        dismiss()
                    }
                }

                Button("Cancel", role: .cancel) {}
            } message: {
                Text(
                    "Orbit will forget your current Free TV and use \(appModel.pendingProCandidateName ?? "this TV") instead. You can add multiple TVs with Orbit Pro."
                )
            }
            .task {
                // An old failure is not about this visit.
                purchases.errorMessage = nil

                if let pending = purchases.pendingProductID {
                    selectedID = pending
                }

                await purchases.refreshForForeground()
            }
            .task(id: purchases.products.map(\.id)) {
                await updateWeeklyTrial()
            }
            .sheet(isPresented: $showLifetimeCelebration) {
                LifetimeCelebrationView {
                    appModel.resumePendingProSelection()
                    dismiss()
                }
            }
            .alert(
                "You’re on Orbit Pro Yearly",
                isPresented: $showUpgradeConfirmation
            ) {
                Button("Done") {
                    appModel.resumePendingProSelection()
                    dismiss()
                }
            } message: {
                Text("Yearly started today and replaced Weekly.")
            }
        }
        // On the stack, not the screen: opening Terms must not forget
        // the TV this purchase is for.
        .onDisappear {
            appModel.clearPendingProSelection()
        }
    }

    // MARK: Header

    private var closeButton: some View {
        Button {
            dismiss()
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 44, height: 44)
                .background(Circle().fill(Color.orbitSurface))
                .contentShape(Circle())
        }
        .buttonStyle(OrbitPressStyle(cornerRadius: 22))
        .accessibilityLabel("Close")
        .padding(.leading, OrbitLayout.margin)
        .padding(.top, isSmall ? 12 : 16)
    }

    private var hero: some View {
        let badgeSize: CGFloat = isSmall ? 44 : 56

        return VStack(spacing: isSmall ? 6 : 12) {
            if let heroImage {
                OrbitBadge(symbol: .icon(heroImage), size: badgeSize)
            } else {
                OrbitMark(size: isSmall ? 36 : badgeSize)
                    .accessibilityHidden(true)
            }

            VStack(spacing: 4) {
                Text(heroTitle)
                    .font(isSmall ? .title.bold() : .largeTitle.bold())
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    .minimumScaleFactor(0.7)
                    .accessibilityAddTraits(.isHeader)

                Text(heroMessage)
                    .font(isSmall ? .subheadline : .body)
                    .foregroundStyle(Color.orbitSecondary)
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, isSmall ? 12 : 16)
    }

    private var heroImage: String? {
        if hideWeekly { return nil }
        return feature?.systemImage ?? (secondTVName == nil ? nil : "tv")
    }

    private var heroTitle: String {
        if hideWeekly { return "Keep Orbit Pro" }
        if let feature { return feature.title }
        if let secondTVName { return "Add \(secondTVName)" }
        return "Get the full remote."
    }

    private var heroMessage: String {
        if hideWeekly {
            return PaywallText.trialEnding(purchases.trialEndDate)
        }
        if let feature {
            return feature == .swipe ? "Part of Orbit Pro." : "Part of Orbit Pro. Varies by TV."
        }
        if secondTVName != nil { return "Free includes one TV. Pro adds them all." }
        return "More control. Apps and typing vary by TV."
    }

    // MARK: Features

    private var featureList: some View {
        // The trial screen has one plan less, so its list can breathe.
        let spacing: CGFloat = switch (isSmall, hideWeekly) {
        case (true, false): 4
        case (true, true): 10
        case (false, false): 8
        case (false, true): 16
        }

        return VStack(alignment: .leading, spacing: spacing) {
            ForEach(featureRows) { row in
                HStack(spacing: 14) {
                    OrbitBadge(
                        symbol: .icon(row.icon),
                        size: isSmall ? 34 : 44
                    )

                    VStack(alignment: .leading, spacing: 0) {
                        Text(row.title)
                            .font(isSmall ? .subheadline.weight(.semibold) : .headline)
                        if showsFeatureDetails {
                            Text(row.detail)
                                .font(.footnote)
                                .foregroundStyle(Color.orbitSecondary)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    /// At the largest regular text sizes the plans need the room. At
    /// accessibility sizes everything scrolls, so the details return.
    private var showsFeatureDetails: Bool {
        dynamicTypeSize < .xxLarge || dynamicTypeSize.isAccessibilitySize
    }

    private struct FeatureRow: Identifiable {
        let icon: String
        let title: String
        let detail: String

        var id: String { title }

        static let control = FeatureRow(
            icon: "keyboard",
            title: "Swipe pad and keyboard",
            detail: "Search without hunting for letters"
        )
        static let apps = FeatureRow(
            icon: "square.grid.2x2",
            title: "Your TV’s apps",
            detail: "Open one in a tap, favorites first"
        )
        static let tvs = FeatureRow(
            icon: "tv",
            title: "Every TV in the house",
            detail: "One remote for all of them"
        )
        static let layout = FeatureRow(
            icon: "slider.horizontal.3",
            title: "Your own remote layout",
            detail: "Keep the buttons you use, hide the rest"
        )
    }

    /// The reason they came is the first row.
    private var featureRows: [FeatureRow] {
        if secondTVName != nil { return [.tvs, .control, .apps] }
        if feature == .apps { return [.apps, .control, .tvs, .layout] }
        return [.control, .apps, .tvs, .layout]
    }

    // MARK: Plans

    private var planList: some View {
        VStack(spacing: 8) {
            ForEach(planIDs, id: \.self) { id in
                Button {
                    guard selectedID != id else { return }
                    selectedID = id
                    purchases.errorMessage = nil
                    Haptics.shared.play(.selection)
                } label: {
                    let product = purchases.product(id: id)

                    PaywallPlanRow(
                        name: Self.name(of: id),
                        detail: detail(of: id, product: product),
                        price: product?.displayPrice,
                        unit: Self.unit(of: id),
                        badge: id == PurchaseManager.yearlyID ? "Best value" : nil,
                        isSelected: currentID == id,
                        isRoomy: hideWeekly
                    )
                }
                .buttonStyle(OrbitPressStyle(cornerRadius: 24))
                .accessibilityAddTraits(currentID == id ? .isSelected : [])
                .disabled(purchases.products.isEmpty || purchases.isPurchasing)
            }
        }
    }

    private static func name(of id: String) -> String {
        switch id {
        case PurchaseManager.weeklyID: "Weekly"
        case PurchaseManager.lifetimeID: "Lifetime"
        default: "Yearly"
        }
    }

    private static func unit(of id: String) -> String {
        switch id {
        case PurchaseManager.weeklyID: "a week"
        case PurchaseManager.lifetimeID: "once"
        default: "a year"
        }
    }

    private func detail(of id: String, product: Product?) -> String {
        switch id {
        case PurchaseManager.lifetimeID:
            return "Pay once, no renewal"

        case PurchaseManager.weeklyID:
            guard let weeklyTrial else { return "Billed every week" }
            return "\(PaywallText.duration(weeklyTrial)) free first"

        default:
            guard let product else { return "Billed once a year" }

            if hideWeekly,
               let weekly = purchases.product(id: PurchaseManager.weeklyID),
               let percent = PaywallText.percentSaved(
                    yearly: product.price,
                    weekly: weekly.price
               ) {
                return "\(percent)% less than Weekly"
            }

            return "\((product.price / 12).formatted(product.priceFormatStyle)) a month"
        }
    }

    private var pricesUnavailable: some View {
        VStack(spacing: 4) {
            Text("Prices didn’t load")
                .font(.headline)
            Text("Check your internet, then try again.\nYour free remote still works.")
                .font(.subheadline)
                .foregroundStyle(Color.orbitSecondary)
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    // MARK: Buying

    @ViewBuilder
    private var footer: some View {
        VStack(spacing: 0) {
            if let failure {
                OrbitErrorText(failure, font: .footnote)
            }

            if let paymentNote {
                // A failure takes one line, so the note gives one up.
                Text(
                    failure == nil
                        ? paymentNote
                        : paymentNote.replacingOccurrences(of: "\n", with: " ")
                )
                .font(.footnote)
                .foregroundStyle(Color.orbitSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            }
        }

        mainButton

        if secondTVName != nil, appModel.canReplaceFreeTVWithPendingCandidate {
            Button {
                showReplaceConfirmation = true
            } label: {
                // A long TV name must not push out what the button does.
                ViewThatFits(in: .horizontal) {
                    Text("Use \(secondTVName ?? "This TV") Instead")
                        .lineLimit(1)
                    Text("Use This TV Instead")
                }
            }
            .buttonStyle(OrbitSecondaryButtonStyle())
            .disabled(purchases.isPurchasing)
        }

        links
    }

    /// Failed prices have their own message in the middle of the screen.
    private var failure: String? {
        purchases.errorMessage == PurchaseManager.loadFailedMessage
            ? nil
            : purchases.errorMessage
    }

    /// What will be charged and when, right above the button. Always
    /// two lines, so picking another plan never moves the plans.
    private var paymentNote: String? {
        if purchases.products.isEmpty {
            return purchases.productsUnavailable
                ? nil
                : "Getting prices from the App Store.\nThis should only take a moment."
        }

        if isWaitingForApproval {
            return "Pro turns on by itself once it’s approved.\nYou can close this and keep using Orbit."
        }

        guard let product = purchases.product(id: currentID) else { return nil }
        let price = product.displayPrice

        switch currentID {
        case PurchaseManager.lifetimeID:
            // Apple keeps a subscription running after a one-time purchase.
            return hideWeekly
                ? "\(price) once. This doesn’t stop Weekly.\nCancel Weekly in the App Store too."
                : "\(price) once.\nNot a subscription."

        case PurchaseManager.weeklyID:
            if let weeklyTrial, let end = PaywallText.end(of: weeklyTrial) {
                let date = end.formatted(.dateTime.month(.abbreviated).day())
                return "Free until \(date), then \(price) a week.\nRenews until you cancel."
            }
            return "\(price) a week.\nRenews until you cancel."

        default:
            if hideWeekly {
                let start = "\(price) a year, starting today. Replaces Weekly."
                guard let weekly = purchases.product(id: PurchaseManager.weeklyID) else {
                    return start
                }
                return "\(start)\nDo nothing and Weekly continues at \(weekly.displayPrice) a week."
            }
            return "\(price) a year.\nRenews until you cancel."
        }
    }

    @ViewBuilder
    private var mainButton: some View {
        if purchases.products.isEmpty {
            if purchases.productsUnavailable {
                Button("Try Again") {
                    Task { await purchases.refresh() }
                }
                .buttonStyle(OrbitPrimaryButtonStyle())
            } else {
                Button("Loading Prices…") {}
                    .buttonStyle(OrbitPrimaryButtonStyle())
                    .disabled(true)
            }
        } else {
            Button(action: buy) {
                if purchases.isPurchasing {
                    ProgressView()
                        .accessibilityLabel("Working")
                } else {
                    Text(buyTitle)
                }
            }
            .buttonStyle(OrbitPrimaryButtonStyle())
            .disabled(purchases.isPurchasing || isWaitingForApproval)
        }
    }

    private var buyTitle: String {
        if isWaitingForApproval { return "Waiting for Approval" }

        switch currentID {
        case PurchaseManager.lifetimeID:
            return "Get Lifetime"
        case PurchaseManager.weeklyID:
            return weeklyTrial == nil ? "Get Weekly" : "Start Free Trial"
        default:
            return hideWeekly ? "Switch to Yearly" : "Get Yearly"
        }
    }

    private func buy() {
        let id = currentID
        guard let product = purchases.product(id: id) else { return }

        Task {
            guard await purchases.purchase(product) else { return }

            if id == PurchaseManager.lifetimeID {
                // Its Done button resumes and closes this screen.
                showLifetimeCelebration = true
            } else if hideWeekly {
                showUpgradeConfirmation = true
            } else {
                appModel.resumePendingProSelection()
                dismiss()
            }
        }
    }

    private var links: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 0))
            : AnyLayout(HStackLayout(spacing: 0))

        return layout {
            Button {
                restore()
            } label: {
                linkLabel("Restore Purchases")
            }
            .disabled(purchases.isPurchasing)

            NavigationLink {
                TermsOfServiceView()
            } label: {
                linkLabel("Terms")
            }

            NavigationLink {
                PrivacyPolicyView()
            } label: {
                linkLabel("Privacy")
            }
        }
        .buttonStyle(.plain)
        .padding(.top, -6)
        .padding(.bottom, isSmall ? -12 : 0)
    }

    private func linkLabel(_ title: String) -> some View {
        Text(title)
            .font(.footnote.weight(.medium))
            .foregroundStyle(Color.orbitSecondary)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .padding(.horizontal, 10)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
    }

    private func restore() {
        Task {
            await purchases.restore()

            // The trial upgrade is opened by someone who already has Pro.
            if purchases.isPremium, !hideWeekly {
                appModel.resumePendingProSelection()
                dismiss()
            }
        }
    }

    private func updateWeeklyTrial() async {
        guard let subscription = purchases.product(
                id: PurchaseManager.weeklyID
              )?.subscription,
              let offer = subscription.introductoryOffer,
              offer.paymentMode == .freeTrial,
              await subscription.isEligibleForIntroOffer else {
            weeklyTrial = nil
            return
        }

        weeklyTrial = offer.period
    }
}

/// One plan: its name, then its price. Both read before anything else.
private struct PaywallPlanRow: View {
    let name: String
    let detail: String
    let price: String?
    let unit: String
    let badge: String?
    let isSelected: Bool
    var isRoomy = false

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let isLarge = dynamicTypeSize.isAccessibilitySize
        let columns = isLarge
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 12))
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)

        HStack(spacing: 12) {
            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 23))
                .foregroundStyle(isSelected ? Color.primary : .orbitSecondary)
                .accessibilityHidden(true)

            columns {
                VStack(alignment: .leading, spacing: 0) {
                    nameLine
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(Color.orbitSecondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: isLarge ? .leading : .trailing, spacing: 0) {
                    if let price {
                        Text(price)
                            .font(.body.bold())
                        Text(unit)
                            .font(.footnote)
                            .foregroundStyle(Color.orbitSecondary)
                    } else {
                        Capsule()
                            .fill(Color.orbitBadge)
                            .frame(width: 64, height: 16)
                            .accessibilityLabel("Loading price")
                    }
                }
                .fixedSize(horizontal: !isLarge, vertical: false)
            }
        }
        .foregroundStyle(.primary)
        .multilineTextAlignment(.leading)
        .padding(.leading, 16)
        .padding(.trailing, 18)
        .padding(.vertical, OrbitLayout.isSmallPhone ? 7 : 10)
        .frame(minHeight: (OrbitLayout.isSmallPhone ? 54 : 64) + (isRoomy ? 6 : 0))
        .background(shape.fill(Color.orbitSurface))
        .overlay {
            if isSelected {
                shape.strokeBorder(Color.primary, lineWidth: 2)
            }
        }
        .contentShape(shape)
        .accessibilityElement(children: .combine)
    }

    private var nameLine: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                nameText
                badgeText
            }
            VStack(alignment: .leading, spacing: 4) {
                nameText
                badgeText
            }
        }
    }

    private var nameText: some View {
        Text(name).font(.headline)
    }

    @ViewBuilder
    private var badgeText: some View {
        if let badge {
            Text(badge)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(Capsule().fill(Color.orbitBadge))
        }
    }
}

/// Celebration sheet shown right after a successful Lifetime
/// purchase — replaces the usual paywall dismissal.
private struct LifetimeCelebrationView: View {
    let onDone: () -> Void

    @State private var appeared = false

    var body: some View {
        VStack(spacing: 22) {
            OrbitMark(size: 84)
                .opacity(appeared ? 1 : 0)

            VStack(spacing: 8) {
                Text("Orbit Pro, forever.")
                    .font(.title2.weight(.bold))
                    .multilineTextAlignment(.center)

                Text(
                    "You own Orbit Pro for good. No renewals, no price changes — every future Pro feature is yours."
                )
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            }

            Button("Done") {
                onDone()
            }
            .buttonStyle(OrbitPrimaryButtonStyle(height: 50))
            .padding(.top, 4)
        }
        .padding(.horizontal, 24)
        .padding(.top, 28)
        .padding(.bottom, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.orbitBackground)
        .onAppear {
            Haptics.shared.play(.success)

            withAnimation(OrbitMotion.fade) {
                appeared = true
            }
        }
        .presentationDetents([.medium])
    }
}

struct PrivacyPolicyView: View {
    var body: some View {
        OrbitPage {
            LegalDocument(
                updated: "October 6, 2026",
                sections: [
                    (
                        "Overview",
                        "Orbit is designed to control supported televisions on your local network. Orbit does not require an Orbit account."
                    ),
                    (
                        "Local Network Access",
                        "Orbit uses local network access to discover supported televisions and send remote-control commands. These commands stay on your local network and are not routed through an Orbit remote-control server."
                    ),
                    (
                        "Information We Do Not Collect",
                        "Orbit does not require your name, profile, or account to use the core remote. Device pairing credentials, when required, are stored on your device."
                    ),
                    (
                        "Purchases",
                        "Subscriptions are processed by Apple through the App Store and StoreKit. Orbit does not receive your full payment-card information."
                    ),
                    (
                        "Support",
                        "If you contact Orbit through Settings → Help, information you voluntarily send may be used to respond to your request."
                    ),
                    (
                        "Controller",
                        "Controller: the Orbit developer identified on the App Store product page.\nSupport: use Settings → Help in Orbit."
                    )
                ]
            )
        }
        .navigationTitle("Privacy Policy")
    }
}

struct TermsOfServiceView: View {
    var body: some View {
        OrbitPage {
            LegalDocument(
                updated: "October 6, 2026",
                sections: [
                    (
                        "Acceptance of Terms",
                        "By using Orbit, you agree to these Terms of Service."
                    ),
                    (
                        "Description of Service",
                        "Orbit provides local remote-control functionality for compatible smart televisions and streaming TV devices on your Wi-Fi network."
                    ),
                    (
                        "Compatibility",
                        "Compatibility can vary by manufacturer, model, firmware, television settings, and local network configuration."
                    ),
                    (
                        "Subscriptions",
                        "Paid subscriptions are offered through Apple’s App Store. Available pricing and billing terms are shown before purchase. Orbit offers weekly, monthly, and yearly subscription options and a one-time lifetime purchase where available. Payment is charged to your Apple Account. Subscriptions renew automatically unless canceled at least 24 hours before renewal. Manage or cancel them in App Store Subscriptions."
                    ),
                    (
                        "Availability",
                        "Local network conditions and television state can affect whether commands are delivered. Orbit cannot guarantee continuous connectivity to third-party television software."
                    ),
                    (
                        "Contact",
                        "Controller: the Orbit developer identified on the App Store product page.\nSupport: use Settings → Help in Orbit."
                    )
                ]
            )
        }
        .navigationTitle("Terms of Service")
    }
}

private struct AcknowledgementsView: View {
    var body: some View {
        OrbitPage {
            VStack(alignment: .leading, spacing: 14) {
                Text("AndroidTVRemoteControl")
                    .font(.headline)

                Text(
                    "Copyright © 2023 Roman Odyshew"
                )
                .font(.subheadline)
                .foregroundStyle(Color.orbitSecondary)

                Text(
                    "Orbit uses AndroidTVRemoteControl for Google / Android TV Remote Service v2 key codes and messages. The package is pinned to a reviewed revision and distributed under the MIT License."
                )
                .font(.body)
                .foregroundStyle(Color.orbitSecondary)

                Text("samsung-tv-mcp")
                    .font(.headline)

                Text("Copyright © 2026 Marcelo Alvarenga Junior")
                    .font(.subheadline)
                    .foregroundStyle(Color.orbitSecondary)

                Text("Orbit’s way of finding and opening apps on Samsung TVs, and its list of app IDs, are based on samsung-tv-mcp, distributed under the MIT License.")
                    .font(.body)
                    .foregroundStyle(Color.orbitSecondary)

                Text(mitLicense)
                    .font(.footnote.monospaced())
                    .textSelection(.enabled)
            }
        }
        .navigationTitle("Acknowledgements")
    }

    private var mitLicense: String {
        """
        MIT License

        Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:

        The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.

        THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
        """
    }
}

private struct LegalDocument: View {
    let updated: String
    let sections: [(String, String)]

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Last updated: \(updated)")
                .font(.footnote)
                .foregroundStyle(Color.orbitSecondary)

            ForEach(Array(sections.enumerated()), id: \.offset) { _, section in
                VStack(alignment: .leading, spacing: 4) {
                    Text(section.0)
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)

                    Text(section.1)
                        .foregroundStyle(Color.orbitSecondary)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

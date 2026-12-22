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
    @State private var showManageSubscriptions = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Toggle("Haptic Feedback", isOn: $hapticsEnabled)
                    Toggle("Keep Screen Awake", isOn: $keepScreenAwake)
                    Toggle("Dark Mode", isOn: $darkMode)
                } footer: {
                    Text(
                        "When Dark Mode is off, Orbit follows your iPhone appearance."
                    )
                }

                Section("Remote") {
                    if appModel.purchases.isPremium {
                        NavigationLink {
                            CustomRemoteView()
                        } label: {
                            Label(
                                "Customize Remote",
                                systemImage:
                                    "slider.horizontal.3"
                            )
                        }
                    } else {
                        Button {
                            showPremium = true
                        } label: {
                            Label(
                                "Customize Remote",
                                systemImage:
                                    "slider.horizontal.3"
                            )
                        }
                    }
                }

                Section {
                    HStack {
                        Text("Current plan")
                        Spacer()
                        Text(currentPlanLabel)
                            .foregroundStyle(.secondary)
                    }

                    if appModel.purchases.isPremium {
                        Button {
                            showManageSubscriptions = true
                        } label: {
                            Label(
                                "Manage Subscription",
                                systemImage:
                                    "calendar.badge.clock"
                            )
                        }
                    } else {
                        Button {
                            showPremium = true
                        } label: {
                            Label(
                                "View Orbit Pro",
                                systemImage: "sparkles"
                            )
                        }
                    }

                    Button("Restore Purchases") {
                        Task {
                            await appModel.purchases.restore()

                            if appModel.purchases.isPremium {
                                appModel.resumePendingProSelection()
                                dismiss()
                            }
                        }
                    }
                    .disabled(appModel.purchases.isPurchasing)

                    if let error = appModel.purchases.errorMessage {
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    HStack(spacing: 8) {
                        Text("Orbit Pro")

                        if appModel.purchases.isPremium {
                            Label(
                                "Orbit Pro active",
                                systemImage: "checkmark"
                            )
                            .labelStyle(.titleAndIcon)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.green)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(
                                Capsule()
                                    .fill(Color.green.opacity(0.12))
                            )
                        }
                    }
                } footer: {
                    if appModel.purchases.hasLifetime
                        && appModel.purchases.hasActiveSubscription {
                        Text(
                            "You have Orbit Pro Lifetime and an active subscription. Apple doesn’t cancel the subscription automatically — cancel it in Settings → Apple Account → Subscriptions to stop future charges."
                        )
                    } else {
                        Text(
                            "Manage your plan, billing, and renewal in the App Store."
                        )
                    }
                }

                Section("Support & Legal") {
                    NavigationLink {
                        SupportView()
                    } label: {
                        Label(
                            "Support",
                            systemImage:
                                "lifepreserver"
                        )
                    }

                    NavigationLink {
                        FAQView()
                    } label: {
                        Label(
                            "FAQ",
                            systemImage:
                                "questionmark.circle"
                        )
                    }

                    NavigationLink {
                        PrivacyPolicyView()
                    } label: {
                        Label(
                            "Privacy Policy",
                            systemImage:
                                "hand.raised"
                        )
                    }

                    NavigationLink {
                        TermsOfServiceView()
                    } label: {
                        Label(
                            "Terms of Service",
                            systemImage:
                                "doc.text"
                        )
                    }

                    NavigationLink {
                        AcknowledgementsView()
                    } label: {
                        Label(
                            "Acknowledgements",
                            systemImage:
                                "shippingbox"
                        )
                    }
                }

                Section {
                    HStack {
                        Text("Version")
                        Spacer()
                        Text(appVersion)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.orbitBackground)
            .navigationTitle("Settings")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
            .sheet(isPresented: $showPremium) {
                PremiumView()
            }
            .manageSubscriptionsSheet(
                isPresented:
                    $showManageSubscriptions
            )
        }
    }

    private var currentPlanLabel: String {
        guard appModel.purchases.isPremium else {
            return "Free"
        }

        switch appModel.purchases.activeProductID {
        case PurchaseManager.monthlyID:
            return "Monthly"
        case PurchaseManager.weeklyID:
            return "Weekly"
        case PurchaseManager.yearlyID:
            return "Yearly"
        case PurchaseManager.lifetimeID:
            return "Orbit Pro · Lifetime"
        default:
            return "Pro"
        }
    }

    private var appVersion: String {
        let version = Bundle.main.object(
            forInfoDictionaryKey: "CFBundleShortVersionString"
        ) as? String ?? "—"

        let build = Bundle.main.object(
            forInfoDictionaryKey: "CFBundleVersion"
        ) as? String ?? "—"

        return "\(version) (\(build))"
    }
}

private struct SupportView: View {
    @Environment(AppModel.self) private var appModel

    private let issueURL = URL(
        string:
            "https://github.com/dantopspin/orbit-tv-app/issues/new?title=Orbit%20support%20request"
    )!

    var body: some View {
        Form {
            Section {
                Link(destination: issueURL) {
                    Label(
                        "Contact Support",
                        systemImage:
                            "message"
                    )
                }

                ShareLink(
                    item: diagnosticReport,
                    subject:
                        Text("Orbit diagnostics")
                ) {
                    Label(
                        "Share Diagnostics",
                        systemImage:
                            "square.and.arrow.up"
                    )
                }
            } footer: {
                Text(
                    "Support requests currently open Orbit’s public issue tracker. Don’t include personal information, pairing codes, or TV network addresses."
                )
            }

            Section("Diagnostic Report") {
                Text(diagnosticReport)
                    .font(.footnote.monospaced())
                    .textSelection(.enabled)
            }

            Section {
                Text(
                    "The report intentionally excludes TV IP addresses, device IDs, pairing tokens, PINs, and text typed through the remote."
                )
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
        }
        .scrollContentBackground(.hidden)
        .background(Color.orbitBackground)
        .navigationTitle("Support")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var diagnosticReport: String {
        let version =
            Bundle.main.object(
                forInfoDictionaryKey:
                    "CFBundleShortVersionString"
            ) as? String ?? "—"

        let build =
            Bundle.main.object(
                forInfoDictionaryKey:
                    "CFBundleVersion"
            ) as? String ?? "—"

        let platform =
            appModel.currentDevice?
                .platform.displayName
            ?? "No TV selected"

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
        Orbit \(version) (\(build))
        iOS \(UIDevice.current.systemVersion)
        TV platform: \(platform)
        Connection: \(appModel.connectionState.label)
        Plan: \(plan)
        Capabilities: \(capabilities.isEmpty ? "none reported" : capabilities)
        """
    }
}

private struct CustomRemoteView: View {
    @Environment(AppModel.self) private var appModel

    var body: some View {
        Form {
            Section("Default Control") {
                Picker(
                    "Open with",
                    selection: Binding(
                        get: { appModel.customization.preferences.defaultMode },
                        set: { appModel.customization.setDefaultMode($0) }
                    )
                ) {
                    ForEach(RemoteControlMode.allCases, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
            }

            Section("Visible Controls") {
                Toggle(
                    "Input",
                    isOn: Binding(
                        get: { appModel.customization.preferences.showInput },
                        set: { appModel.customization.setShowInput($0) }
                    )
                )

                Toggle(
                    "Playback",
                    isOn: Binding(
                        get: { appModel.customization.preferences.showPlayback },
                        set: { appModel.customization.setShowPlayback($0) }
                    )
                )

                Toggle(
                    "Keyboard",
                    isOn: Binding(
                        get: { appModel.customization.preferences.showKeyboard },
                        set: { appModel.customization.setShowKeyboard($0) }
                    )
                )

                Toggle(
                    "Apps",
                    isOn: Binding(
                        get: { appModel.customization.preferences.showApps },
                        set: { appModel.customization.setShowApps($0) }
                    )
                )
            }

            Section {
                Button("Reset to Default") {
                    appModel.customization.reset()
                }
            } footer: {
                Text("Core navigation, Home, Back and volume controls remain available when the connected TV supports them.")
            }
        }
        .scrollContentBackground(.hidden)
        .background(Color.orbitBackground)
        .navigationTitle("Customize Remote")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct FAQView: View {
    var body: some View {
        List {
            Section("How does Orbit connect?") {
                Text("Orbit controls supported TVs over your local Wi-Fi network. Your iPhone and TV need to be on the same local network for normal control.")
            }

            Section("Do I need an account?") {
                Text("No. Orbit does not require an Orbit account.")
            }

            Section("Why can’t Orbit find my TV?") {
                Text(
                    "Make sure the TV is powered on and using the same Wi-Fi as your iPhone. If it still doesn’t appear, scan again or use Enter TV Address."
                )
            }

            Section("Where do I find my TV address?") {
                Text(
                    "Samsung: Settings → Connection or General → Network → Network Status → IP Settings.\n\nLG: Settings → Network → Wi-Fi Connection → your Wi-Fi network.\n\nGoogle TV: Settings → Network & Internet → your Wi-Fi network.\n\nMenu names can vary by model."
                )
            }

            Section("I pressed Deny on my Samsung TV") {
                Text(
                    "On the TV, open Settings → General (or General & Privacy) → External Device Manager → Device Connection Manager → Device List, remove Orbit, then return to Orbit, tap Reconnect, and choose Allow."
                )
            }

            Section("Why can’t Orbit turn my TV on?") {
                Text(
                    "If Orbit can’t reach a TV that is off, turn it on with the TV’s own remote or power button. Orbit will reconnect automatically when the TV becomes available."
                )
            }

            Section("I denied Local Network access") {
                Text(
                    "Open iPhone Settings → Orbit → Local Network and turn it on. Return to Orbit and it will search again automatically."
                )
            }
        }
        .scrollContentBackground(.hidden)
        .background(Color.orbitBackground)
        .navigationTitle("FAQ")
    }
}

private struct PaywallLayout {
    let availableHeight: CGFloat
    let constrained: Bool
    let fillsAvailableHeight: Bool

    private var progress: CGFloat {
        guard !constrained else { return 0 }

        return min(
            max(
                (availableHeight - 560) / 280,
                0
            ),
            1
        )
    }

    var horizontalPadding: CGFloat {
        constrained ? 16 : 18 + (4 * progress)
    }

    var verticalPadding: CGFloat {
        constrained ? 8 : 10 + (2 * progress)
    }

    var sectionMinimumGap: CGFloat {
        constrained ? 8 : 12 + (6 * progress)
    }

    var minorMinimumGap: CGFloat {
        constrained ? 6 : 9 + (4 * progress)
    }

    var headerSpacing: CGFloat {
        constrained ? 4 : 6 + (3 * progress)
    }

    var markSize: CGFloat {
        constrained ? 32 : 40 + (6 * progress)
    }

    var featureSpacing: CGFloat {
        constrained ? 7 : 10 + (5 * progress)
    }

    var planSpacing: CGFloat {
        constrained ? 8 : 10 + (4 * progress)
    }

    var purchaseSpacing: CGFloat {
        constrained ? 6 : 8 + (5 * progress)
    }

    var footerSpacing: CGFloat {
        constrained ? 3 : 4 + (4 * progress)
    }

    var footerGap: CGFloat {
        constrained ? 14 : 18 + (12 * progress)
    }

    var planVerticalPadding: CGFloat {
        constrained ? 9 : 12 + (2 * progress)
    }

    var ctaHeight: CGFloat {
        constrained ? 46 : 48 + (4 * progress)
    }

}

struct PremiumView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// Names the Pro feature that led here, e.g.
    /// "Type with your iPhone keyboard". When nil the paywall shows its
    /// general headline.
    var featureHeadline: String?

    /// Set from the trial banner's "Switch to Yearly" button: hides the
    /// weekly row so the choice is Yearly (preselected) or Lifetime —
    /// an upgrade in the same subscription group, not a second purchase.
    var hideWeekly = false

    @State private var selectedID = PurchaseManager.yearlyID
    @State private var weeklyTrialEligible = false
    @State private var showReplaceConfirmation = false
    @State private var showLifetimeCelebration = false
    @State private var showUpgradeConfirmation = false

    var body: some View {
        NavigationStack {
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    ScrollView {
                        paywallContent(
                            layout: PaywallLayout(
                                availableHeight: 0,
                                constrained: true,
                                fillsAvailableHeight: false
                            )
                        )
                    }
                    .scrollBounceBehavior(.basedOnSize)
                } else {
                    GeometryReader { proxy in
                        ViewThatFits(in: .vertical) {
                            paywallContent(
                                layout: PaywallLayout(
                                    availableHeight:
                                        proxy.size.height,
                                    constrained: false,
                                    fillsAvailableHeight: true
                                )
                            )

                            paywallContent(
                                layout: PaywallLayout(
                                    availableHeight:
                                        proxy.size.height,
                                    constrained: true,
                                    fillsAvailableHeight: true
                                )
                            )
                        }
                        .frame(
                            width: proxy.size.width,
                            height: proxy.size.height,
                            alignment: .center
                        )
                    }
                }
            }
            .background(Color.orbitBackground)
            .toolbar {
                ToolbarItem(
                    placement: .cancellationAction
                ) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel("Close")
                }
            }
            .confirmationDialog(
                "Replace your current Free TV?",
                isPresented: $showReplaceConfirmation,
                titleVisibility: .visible
            ) {
                Button("Replace TV", role: .destructive) {
                    if appModel
                        .replaceFreeTVWithPendingCandidate() {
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
                await appModel.purchases.refreshForForeground()
            }
            .task(id: selectedID) {
                await updateWeeklyTrialEligibility()
            }
            .onDisappear {
                appModel.clearPendingProSelection()
            }
            .sheet(isPresented: $showLifetimeCelebration) {
                LifetimeCelebrationView {
                    appModel.resumePendingProSelection()
                    dismiss()
                }
            }
            .alert(
                "You're on Orbit Pro Yearly",
                isPresented: $showUpgradeConfirmation
            ) {
                Button("Done") {
                    appModel.resumePendingProSelection()
                    dismiss()
                }
            } message: {
                Text(
                    "Your upgrade was applied immediately. Apple refunds the unused part of your weekly plan, prorated."
                )
            }
        }
    }

    @ViewBuilder
    private func paywallContent(
        layout: PaywallLayout
    ) -> some View {
        VStack(spacing: 0) {
            paywallHeader(layout: layout)

            sectionSpace(layout)

            if let context =
                appModel.proGateContextMessage {
                proGateContext(
                    context,
                    layout: layout
                )

                sectionSpace(layout)
            }

            premiumBenefits(layout: layout)

            sectionSpace(layout)

            plansSection(layout: layout)

            minorSpace(layout)

            purchaseButton(layout: layout)

            minorSpace(layout)

            purchaseMeta(layout: layout)

            footerSpace(layout)

            paywallFooter(layout: layout)
        }
        .frame(
            maxWidth: .infinity,
            maxHeight:
                layout.fillsAvailableHeight
                ? .infinity
                : nil,
            alignment: .top
        )
        .padding(
            .horizontal,
            layout.horizontalPadding
        )
        .padding(
            .vertical,
            layout.verticalPadding
        )
    }

    @ViewBuilder
    private func sectionSpace(
        _ layout: PaywallLayout
    ) -> some View {
        if layout.fillsAvailableHeight {
            Spacer(
                minLength:
                    layout.sectionMinimumGap
            )
        } else {
            Color.clear
                .frame(
                    height:
                        layout.sectionMinimumGap
                )
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private func minorSpace(
        _ layout: PaywallLayout
    ) -> some View {
        if layout.fillsAvailableHeight {
            Spacer(
                minLength:
                    layout.minorMinimumGap
            )
        } else {
            Color.clear
                .frame(
                    height:
                        layout.minorMinimumGap
                )
                .accessibilityHidden(true)
        }
    }

    /// The quiet zone between the purchase decision and the legal
    /// footer. It takes all leftover height, so the reassurance line
    /// stays with the CTA and the legal block anchors to the bottom.
    @ViewBuilder
    private func footerSpace(
        _ layout: PaywallLayout
    ) -> some View {
        if layout.fillsAvailableHeight {
            Spacer(minLength: layout.footerGap)
                .layoutPriority(1)
        } else {
            Color.clear
                .frame(height: layout.footerGap)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private func paywallHeader(
        layout: PaywallLayout
    ) -> some View {
        VStack(spacing: layout.headerSpacing) {
            OrbitMark(size: layout.markSize)
                .padding(
                    .bottom,
                    layout.constrained ? 2 : 4
                )

            Text("Orbit Pro")
                .font(
                    layout.constrained
                    ? .caption.weight(.semibold)
                    : .subheadline.weight(.semibold)
                )
                .foregroundStyle(.secondary)

            Text(featureHeadline ?? "Get the full remote.")
                .font(
                    layout.constrained
                    ? .title3.bold()
                    : .title2.bold()
                )
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.88)

            Text(
                "More TVs, custom controls, favorite shortcuts."
            )
            .font(
                layout.constrained
                ? .caption
                : .subheadline
            )
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .lineLimit(1)
            .minimumScaleFactor(0.88)
        }
    }

    @ViewBuilder
    private func proGateContext(
        _ context: String,
        layout: PaywallLayout
    ) -> some View {
        VStack(
            spacing:
                layout.constrained ? 4 : 7
        ) {
            Text(context)
                .font(
                    layout.constrained
                    ? .caption2
                    : .caption
                )
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineLimit(2)

            if appModel
                .canReplaceFreeTVWithPendingCandidate {
                Button("Replace My Current TV") {
                    showReplaceConfirmation = true
                }
                .font(
                    .caption.weight(.semibold)
                )
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(
            layout.constrained ? 7 : 10
        )
        .frame(maxWidth: .infinity)
        .orbitRaisedPanel(
            cornerRadius:
                layout.constrained ? 12 : 15,
            shadowOpacity: 0.035
        )
    }

    @ViewBuilder
    private func premiumBenefits(
        layout: PaywallLayout
    ) -> some View {
        VStack(
            alignment: .leading,
            spacing: 0
        ) {
            PremiumFeature(
                icon: "keyboard",
                title: "Touchpad & keyboard",
                compact: layout.constrained
            )
            .padding(.vertical, layout.featureSpacing / 2)

            Divider()
                .background(Color.orbitSeparator)
                .padding(.leading, layout.constrained ? 40 : 46)

            PremiumFeature(
                icon: "square.grid.2x2",
                title: "All your apps & inputs",
                compact: layout.constrained
            )
            .padding(.vertical, layout.featureSpacing / 2)

            Divider()
                .background(Color.orbitSeparator)
                .padding(.leading, layout.constrained ? 40 : 46)

            PremiumFeature(
                icon: "tv.and.mediabox",
                title: "Every TV in the house",
                compact: layout.constrained
            )
            .padding(.vertical, layout.featureSpacing / 2)

            Divider()
                .background(Color.orbitSeparator)
                .padding(.leading, layout.constrained ? 40 : 46)

            PremiumFeature(
                icon: "slider.horizontal.3",
                title: "Your own layout",
                compact: layout.constrained
            )
            .padding(.vertical, layout.featureSpacing / 2)
        }
        .frame(
            maxWidth: .infinity,
            alignment: .leading
        )
        .padding(
            layout.constrained ? 11 : 14
        )
        .orbitRaisedPanel(
            cornerRadius:
                layout.constrained ? 14 : 18,
            shadowOpacity: 0.035
        )
    }

    @ViewBuilder
    private func plansSection(
        layout: PaywallLayout
    ) -> some View {
        VStack(
            spacing: layout.planSpacing
        ) {
            planRow(
                id: PurchaseManager.yearlyID,
                layout: layout
            )

            if hideWeekly,
               let yearly = appModel.purchases.product(
                    id: PurchaseManager.yearlyID
               ),
               let weekly = appModel.purchases.product(
                    id: PurchaseManager.weeklyID
               ),
               weekly.price > 0 {
                Text(
                    Self.yearlySwitchNote(
                        yearly: yearly,
                        weekly: weekly
                    )
                )
                .font(
                    layout.constrained
                    ? .caption2
                    : .caption
                )
                .foregroundStyle(.secondary)
                .frame(
                    maxWidth: .infinity,
                    alignment: .leading
                )
                .padding(
                    .horizontal,
                    layout.constrained ? 13 : 16
                )
                .padding(.top, 3)
            }

            if !hideWeekly {
                planRow(
                    id: PurchaseManager.weeklyID,
                    layout: layout
                )
            }

            planRow(
                id: PurchaseManager.lifetimeID,
                layout: layout
            )

            trialEndNote(layout: layout)
        }
    }

    /// Shows exactly when the selected weekly free trial ends and how
    /// many days remain before the first charge.
    @ViewBuilder
    private func trialEndNote(
        layout: PaywallLayout
    ) -> some View {
        if selectedID == PurchaseManager.weeklyID,
           weeklyTrialEligible,
           let product = appModel.purchases.product(
                id: PurchaseManager.weeklyID
           ),
           let line = Self.trialEndLine(product) {
            Text(line)
                .font(
                    layout.constrained
                    ? .caption2
                    : .caption
                )
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .frame(maxWidth: .infinity)
                .padding(.top, layout.constrained ? 3 : 5)
        }
    }

    @ViewBuilder
    private func purchaseButton(
        layout: PaywallLayout
    ) -> some View {
        Button(
            selectedID == PurchaseManager.weeklyID
                && weeklyTrialEligible
            ? "Start free trial"
            : "Continue"
        ) {
            guard let product =
                    appModel.purchases.product(
                        id: selectedID
                    ) else {
                return
            }

            Task {
                if await appModel.purchases.purchase(
                    product
                ) {
                    if selectedID == PurchaseManager.lifetimeID {
                        // Celebrate the one-time purchase; the sheet's
                        // done button resumes and dismisses.
                        showLifetimeCelebration = true
                    } else if hideWeekly {
                        // Banner upgrade path: confirm the immediate
                        // switch before closing.
                        showUpgradeConfirmation = true
                    } else {
                        appModel
                            .resumePendingProSelection()
                        dismiss()
                    }
                }
            }
        }
        .buttonStyle(
            OrbitPrimaryButtonStyle(
                height: layout.ctaHeight
            )
        )
        .disabled(
            appModel.purchases.product(
                id: selectedID
            ) == nil ||
            appModel.purchases.isPurchasing
        )
        .overlay {
            if appModel.purchases.isPurchasing {
                ProgressView()
                    .tint(
                        Color(
                            uiColor: .systemBackground
                        )
                    )
            }
        }
    }

    @ViewBuilder
    private func purchaseMeta(
        layout: PaywallLayout
    ) -> some View {
        VStack(
            spacing:
                layout.footerSpacing
        ) {
            Text(
                selectedID == PurchaseManager.lifetimeID
                    ? "One-time purchase • No subscription, no renewal"
                    : "Cancel anytime • Managed through Apple"
            )
            .font(.caption2)
            .foregroundStyle(.secondary)

            purchaseStatus(
                compact: layout.constrained
            )
        }
    }

    @ViewBuilder
    private func paywallFooter(
        layout: PaywallLayout
    ) -> some View {
        VStack(
            spacing: layout.footerSpacing
        ) {
            Button("Restore Purchases") {
                Task {
                    await appModel.purchases.restore()

                    if appModel.purchases.isPremium {
                        appModel
                            .resumePendingProSelection()
                        dismiss()
                    }
                }
            }
            .disabled(
                appModel.purchases.isPurchasing
            )
            .font(.footnote.weight(.medium))
            .foregroundStyle(.secondary)
            .frame(minHeight: 44)
            .contentShape(Rectangle())

            Text(
                selectedID == PurchaseManager.lifetimeID
                    ? "Charged to your Apple ID once. Orbit Pro stays unlocked forever on this Apple Account."
                    : "Charged to your Apple ID. Renews automatically unless canceled at least 24 hours before renewal. Manage in App Store Subscriptions."
            )
            .font(.caption2)
            .foregroundStyle(.tertiary)
            .multilineTextAlignment(.center)
            .lineLimit(3)

            HStack(spacing: 20) {
                NavigationLink {
                    TermsOfServiceView()
                } label: {
                    Text("Terms")
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }

                NavigationLink {
                    PrivacyPolicyView()
                } label: {
                    Text("Privacy")
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func purchaseStatus(
        compact: Bool
    ) -> some View {
        if appModel.purchases.isLoading &&
            appModel.purchases.products.isEmpty {
            ProgressView("Loading plans…")
                .font(.caption)
        }

        if appModel.purchases.purchasePending {
            Text(
                compact
                ? "Purchase pending Apple approval."
                : "Purchase pending approval. Orbit Pro will activate automatically when Apple completes it."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .lineLimit(compact ? 1 : 2)
        }

        if let error =
            appModel.purchases.errorMessage {
            VStack(spacing: 4) {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(compact ? 2 : 3)

                if appModel.purchases.products.isEmpty,
                   !appModel.purchases.isLoading {
                    Button("Try Loading Prices Again") {
                        Task {
                            await appModel
                                .purchases.refresh()
                        }
                    }
                    .font(
                        .caption.weight(.semibold)
                    )
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
    }

    private func updateWeeklyTrialEligibility() async {
        guard selectedID == PurchaseManager.weeklyID,
              let product = appModel.purchases.product(
                id: selectedID
              ) else {
            weeklyTrialEligible = false
            return
        }

        weeklyTrialEligible = (await product.subscription?
            .isEligibleForIntroOffer) ?? false
    }

    private func planSubtitle(
        id: String,
        product: Product
    ) -> String {
        if id == PurchaseManager.lifetimeID {
            return "\(product.displayPrice) once • yours forever"
        }

        if id == PurchaseManager.weeklyID,
           weeklyTrialEligible,
           let offer = product.subscription?.introductoryOffer,
           offer.paymentMode == .freeTrial {
            return "\(Self.trialPeriodText(offer.period)) free, then \(product.displayPrice)/week"
        }

        let unit = id == PurchaseManager.weeklyID ? "week" : "year"
        return "\(product.displayPrice) / \(unit)"
    }

    private static func periodComponents(
        _ period: Product.SubscriptionPeriod
    ) -> DateComponents {
        var components = DateComponents()
        let value = period.value

        switch period.unit {
        case .day: components.day = value
        case .week: components.day = 7 * value
        case .month: components.month = value
        case .year: components.year = value
        @unknown default: components.day = value
        }

        return components
    }

    private static func trialEndLine(
        _ product: Product
    ) -> String? {
        guard let offer = product.subscription?.introductoryOffer,
              offer.paymentMode == .freeTrial,
              let end = Calendar.current.date(
                byAdding: periodComponents(offer.period),
                to: .now
              ) else {
            return nil
        }

        let endText = end.formatted(
            date: .abbreviated,
            time: .omitted
        )

        return "Free until \(endText), then \(product.displayPrice)/week. Cancel anytime before."
    }

    private static func trialPeriodText(
        _ period: Product.SubscriptionPeriod
    ) -> String {
        let unit: String
        switch period.unit {
        case .day: unit = period.value == 1 ? "day" : "days"
        case .week: unit = period.value == 1 ? "week" : "weeks"
        case .month: unit = period.value == 1 ? "month" : "months"
        case .year: unit = period.value == 1 ? "year" : "years"
        @unknown default: unit = "days"
        }
        return "\(period.value) \(unit)"
    }

    private static func perMonthText(
        _ product: Product
    ) -> String {
        "\((product.price / 12).formatted(product.priceFormatStyle))/month"
    }

    /// Under the Yearly row in the banner-upgrade paywall: the yearly
    /// total and how many weeks of Weekly it equals, from live prices.
    private static func yearlySwitchNote(
        yearly: Product,
        weekly: Product
    ) -> String {
        let weeks = NSDecimalNumber(
            decimal: yearly.price / weekly.price
        ).doubleValue

        let weeksText = weeks >= 10
            ? "\(Int(weeks.rounded()))"
            : String(format: "%.1f", weeks)

        return "\(yearly.displayPrice) for a full year — about \(weeksText) weeks of Weekly."
    }

    /// Capsule badges on a plan row: yearly leads with the computed
    /// per-month price, lifetime pairs "Pay once" with a live
    /// "months of Yearly" comparison, weekly has none.
    private static func capsuleTexts(
        id: String,
        product: Product,
        yearly: Product?
    ) -> [String] {
        if id == PurchaseManager.yearlyID {
            return ["Best value · \(Self.perMonthText(product))"]
        }

        if id == PurchaseManager.lifetimeID {
            var capsules = ["Pay once"]

            // Computed from the live StoreKit prices, never hardcoded;
            // hidden entirely when either price is unavailable.
            if let yearly,
               yearly.price > 0 {
                let months = NSDecimalNumber(
                    decimal: product.price / (yearly.price / 12)
                ).rounding(
                    accordingToBehavior: NSDecimalNumberHandler(
                        roundingMode: .plain,
                        scale: 0,
                        raiseOnExactness: false,
                        raiseOnOverflow: false,
                        raiseOnUnderflow: false,
                        raiseOnDivideByZero: false
                    )
                ).intValue

                if months > 1 {
                    capsules.append("= \(months) months of Yearly")
                }
            }

            return capsules
        }

        return []
    }

    @ViewBuilder
    private func planRow(
        id: String,
        layout: PaywallLayout
    ) -> some View {
        let product =
            appModel.purchases.product(id: id)
        let yearlyProduct =
            id == PurchaseManager.lifetimeID
            ? appModel.purchases.product(
                id: PurchaseManager.yearlyID
            )
            : nil

        Button {
            selectedID = id
            Haptics.shared.selection()
        } label: {
            HStack(
                spacing:
                    layout.constrained ? 9 : 12
            ) {
                Image(
                    systemName:
                        selectedID == id
                        ? "checkmark.circle.fill"
                        : "circle"
                )
                .font(
                    layout.constrained
                    ? .body
                    : .title3
                )

                VStack(
                    alignment: .leading,
                    spacing:
                        layout.constrained ? 1 : 3
                ) {
                    Text(
                        id ==
                            PurchaseManager.weeklyID
                        ? "Weekly"
                        : id ==
                            PurchaseManager.lifetimeID
                        ? "Lifetime"
                        : "Yearly"
                    )
                    .font(
                        layout.constrained
                        ? .subheadline.weight(
                            .semibold
                        )
                        : .headline
                    )

                    if let product {
                        Text(
                            planSubtitle(
                                id: id,
                                product: product
                            )
                        )
                        .font(
                            layout.constrained
                            ? .caption
                            : .subheadline
                        )
                        .foregroundStyle(.secondary)
                    } else {
                        Text("Loading price…")
                            .font(
                                layout.constrained
                                ? .caption
                                : .subheadline
                            )
                            .foregroundStyle(
                                .secondary
                            )
                    }
                }

                Spacer()

                if let product {
                    let capsules = Self.capsuleTexts(
                        id: id,
                        product: product,
                        yearly: yearlyProduct
                    )

                    HStack(
                        spacing:
                            layout.constrained ? 5 : 6
                    ) {
                        ForEach(
                            Array(
                                capsules.enumerated()
                            ),
                            id: \.offset
                        ) { index, capsuleText in
                            Text(capsuleText)
                                .font(
                                    index == 0
                                    ? .caption.weight(
                                        .semibold
                                    )
                                    : .caption2.weight(
                                        .medium
                                    )
                                )
                                .foregroundStyle(
                                    index == 0
                                    ? Color.primary
                                    : Color.secondary
                                )
                                .lineLimit(1)
                                .padding(
                                    .horizontal,
                                    layout.constrained
                                    ? 8 : 10
                                )
                                .padding(
                                    .vertical,
                                    layout.constrained
                                    ? 3 : 5
                                )
                                .background(
                                    Capsule()
                                        .fill(
                                            Color.primary
                                                .opacity(0.08)
                                        )
                                )
                        }
                    }
                    .fixedSize(
                        horizontal: true,
                        vertical: false
                    )
                }
            }
            .padding(
                .horizontal,
                layout.constrained ? 13 : 16
            )
            .padding(
                .vertical,
                layout.planVerticalPadding
            )
            .background(
                RoundedRectangle(
                    cornerRadius:
                        layout.constrained
                        ? 15 : 18,
                    style: .continuous
                )
                .fill(Color.orbitSurface)
            )
            .overlay(
                RoundedRectangle(
                    cornerRadius:
                        layout.constrained
                        ? 15 : 18,
                    style: .continuous
                )
                .stroke(
                    selectedID == id
                    ? Color.primary
                    : Color.clear,
                    lineWidth:
                        selectedID == id
                        ? 1.5
                        : 0.5
                )
            )
            .shadow(
                color: Color.black.opacity(
                    selectedID == id
                    ? 0.055
                    : 0.035
                ),
                radius:
                    selectedID == id
                    ? 8
                    : 5,
                x: 0,
                y: 3
            )
        }
        .buttonStyle(
            OrbitPressStyle(
                cornerRadius:
                    layout.constrained ? 15 : 18
            )
        )
        .foregroundStyle(.primary)
        .disabled(
            product == nil ||
            appModel.purchases.isPurchasing
        )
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
                .scaleEffect(appeared ? 1 : 0.8)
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
        .overlay {
            ConfettiView()
                .allowsHitTesting(false)
        }
        .onAppear {
            Haptics.shared.tap()

            withAnimation(
                .spring(
                    response: 0.5,
                    dampingFraction: 0.7
                )
            ) {
                appeared = true
            }
        }
        .presentationDetents([.medium])
    }
}

/// Lightweight confetti over the celebration sheet: ~90 seeded
/// pieces falling with sinusoidal drift, fading out after ~2.2s.
private struct ConfettiView: View {
    private struct Piece {
        let x: Double
        let delay: Double
        let fallSpeed: Double
        let spin: Double
        let size: Double
        let drift: Double
        let colorIndex: Int
    }

    private static let palette: [Color] = [
        .green, .orange, .blue, .pink, .yellow, .indigo
    ]

    private let pieces: [Piece]
    @State private var finished = false
    @State private var startDate = Date()

    init() {
        // Deterministic LCG so every celebration looks the same
        // without storing anything.
        var value: UInt32 = 0x5EED
        var built: [Piece] = []

        for _ in 0..<90 {
            value = value &* 1103515245 &+ 12345
            let x = Double((value >> 16) & 0x7FF) / 2048

            value = value &* 1103515245 &+ 12345
            let delay = Double((value >> 16) & 0x7FF) / 2048

            value = value &* 1103515245 &+ 12345
            let speed = Double((value >> 16) & 0x7FF) / 2048

            value = value &* 1103515245 &+ 12345
            let spin = Double((value >> 16) & 0x7FF) / 2048

            value = value &* 1103515245 &+ 12345
            let size = Double((value >> 16) & 0x7FF) / 2048

            value = value &* 1103515245 &+ 12345
            let drift = Double((value >> 16) & 0x7FF) / 2048

            value = value &* 1103515245 &+ 12345
            let colorIndex = Int((value >> 16) & 0x7FF) % 6

            built.append(
                Piece(
                    x: x,
                    delay: delay * 0.6,
                    fallSpeed: 1.0 + speed * 0.6,
                    spin: 240 + spin * 360,
                    size: 6 + size * 6,
                    drift: drift * 2 - 1,
                    colorIndex: colorIndex
                )
            )
        }

        pieces = built
    }

    var body: some View {
        TimelineView(
            .animation(
                minimumInterval: nil,
                paused: finished
            )
        ) { context in
            Canvas { ctx, size in
                let elapsed = context.date.timeIntervalSince(startDate)

                for piece in pieces {
                    let t = elapsed - piece.delay
                    guard t > 0 else { continue }

                    let y = -20 + t * 340 * piece.fallSpeed
                    guard y < size.height + 20 else { continue }

                    let fade = max(0, min(1, 1 - (t - 2.2) / 0.6))
                    guard fade > 0 else { continue }

                    let x = piece.x * size.width
                        + sin(t * 2.2 + piece.drift * 6)
                        * 26 * piece.drift
                    let s = piece.size

                    let path = Path(
                        CGRect(
                            x: -s / 2,
                            y: -s / 2,
                            width: s,
                            height: s * 0.6
                        )
                    ).applying(
                        CGAffineTransform(translationX: x, y: y)
                            .rotated(
                                by: t * piece.spin * .pi / 180
                            )
                    )

                    ctx.fill(
                        path,
                        with: .color(
                            Self.palette[piece.colorIndex]
                                .opacity(fade)
                        )
                    )
                }
            }
        }
        .ignoresSafeArea()
        .onAppear {
            startDate = Date()

            Task {
                try? await Task.sleep(for: .seconds(3))
                finished = true
            }
        }
    }
}

private struct PremiumFeature: View {
    let icon: String
    let title: String
    let compact: Bool

    var body: some View {
        HStack(
            alignment: .center,
            spacing: compact ? 10 : 12
        ) {
            Image(systemName: icon)
                .font(
                    .system(
                        size: compact ? 14 : 16,
                        weight: .semibold
                    )
                )
                .frame(
                    width: compact ? 30 : 34,
                    height: compact ? 30 : 34,
                    alignment: .center
                )
                .background(
                    Circle()
                        .fill(
                            Color.primary.opacity(0.07)
                        )
                )

            Text(title)
                .font(
                    compact
                    ? .subheadline.weight(.semibold)
                    : .headline
                )

            Spacer(minLength: 0)
        }
    }
}

struct PrivacyPolicyView: View {
    var body: some View {
        ScrollView {
            LegalDocument(
                title: "Privacy Policy",
                updated: "October 6, 2026",
                sections: [
                    (
                        "1. Overview",
                        "Orbit is designed to control supported televisions on your local network. Orbit does not require an Orbit account."
                    ),
                    (
                        "2. Local Network Access",
                        "Orbit uses local network access to discover supported televisions and send remote-control commands. These commands stay on your local network and are not routed through an Orbit remote-control server."
                    ),
                    (
                        "3. Information We Do Not Collect",
                        "Orbit does not require your name, profile, or account to use the core remote. Device pairing credentials, when required, are stored on your device."
                    ),
                    (
                        "4. Purchases",
                        "Subscriptions are processed by Apple through the App Store and StoreKit. Orbit does not receive your full payment-card information."
                    ),
                    (
                        "5. Support",
                        "If you contact Orbit through Settings → Support, information you voluntarily send may be used to respond to your request."
                    ),
                    (
                        "6. Controller",
                        "Controller: the Orbit developer identified on the App Store product page.\nSupport: use Settings → Support in Orbit."
                    )
                ]
            )
        }
        .background(Color.orbitBackground)
        .navigationTitle("Privacy Policy")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct TermsOfServiceView: View {
    var body: some View {
        ScrollView {
            LegalDocument(
                title: "Terms of Service",
                updated: "October 6, 2026",
                sections: [
                    (
                        "1. Acceptance of Terms",
                        "By using Orbit, you agree to these Terms of Service."
                    ),
                    (
                        "2. Description of Service",
                        "Orbit provides local remote-control functionality for compatible smart televisions and streaming TV devices on your Wi-Fi network."
                    ),
                    (
                        "3. Compatibility",
                        "Compatibility can vary by manufacturer, model, firmware, television settings, and local network configuration."
                    ),
                    (
                        "4. Subscriptions",
                        "Paid subscriptions are offered through Apple’s App Store. Available pricing and billing terms are shown before purchase. Orbit offers weekly, monthly, and yearly subscription options and a one-time lifetime purchase where available."
                    ),
                    (
                        "5. Availability",
                        "Local network conditions and television state can affect whether commands are delivered. Orbit cannot guarantee continuous connectivity to third-party television software."
                    ),
                    (
                        "6. Contact",
                        "Controller: the Orbit developer identified on the App Store product page.\nSupport: use Settings → Support in Orbit."
                    )
                ]
            )
        }
        .background(Color.orbitBackground)
        .navigationTitle("Terms of Service")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct AcknowledgementsView: View {
    var body: some View {
        ScrollView {
            VStack(
                alignment: .leading,
                spacing: 18
            ) {
                Text("Third-Party Software")
                    .font(.largeTitle.bold())

                Text("AndroidTVRemoteControl")
                    .font(.headline)

                Text(
                    "Copyright © 2023 Roman Odyshew"
                )
                .font(.subheadline)
                .foregroundStyle(.secondary)

                Text(
                    "Orbit uses AndroidTVRemoteControl for Google / Android TV Remote Service v2 session and wire-protocol support. The package is pinned to a reviewed revision and distributed under the MIT License."
                )
                .font(.body)
                .foregroundStyle(.secondary)

                Text(mitLicense)
                    .font(.footnote.monospaced())
                    .textSelection(.enabled)
            }
            .padding(22)
            .frame(
                maxWidth: .infinity,
                alignment: .leading
            )
        }
        .background(Color.orbitBackground)
        .navigationTitle("Acknowledgements")
        .navigationBarTitleDisplayMode(.inline)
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
    let title: String
    let updated: String
    let sections: [(String, String)]

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            Text(title)
                .font(.largeTitle.bold())

            Text("Last updated: \(updated)")
                .font(.footnote)
                .foregroundStyle(.secondary)

            ForEach(Array(sections.enumerated()), id: \.offset) { _, section in
                VStack(alignment: .leading, spacing: 7) {
                    Text(section.0)
                        .font(.headline)

                    Text(section.1)
                        .font(.body)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

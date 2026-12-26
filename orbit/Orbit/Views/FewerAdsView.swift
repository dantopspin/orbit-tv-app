import SwiftUI

// MARK: - What to change

/// One TV setting, by the name the TV gives it.
struct AdSetting: Equatable, Identifiable {
    let name: String
    /// What to do with it, shown large on its step.
    let action: String
    let detail: String
    /// The menus to open, starting from the TV's Home screen.
    let path: [String]
    /// What to change once there, when the name alone doesn't say.
    var instruction: String?
    var missingNote: String?

    var id: String { name }
}

/// The settings that cut tracking and ads based on viewing, per TV brand
/// and menu version. Orbit only shows where they are; it changes nothing
/// on the TV by itself.
struct FewerAdsGuide: Equatable {
    struct Version: Equatable, Identifiable {
        let name: String
        let settings: [AdSetting]

        var id: String { name }
    }

    let intro: String
    let versionTitle: String
    let versionIcon: String
    let versions: [Version]
    let defaultVersion: String
    let note: String
    /// The menu paths come from the TV maker's own help pages, or were
    /// followed on a real TV. Others never reach a release build.
    let isConfirmed: Bool

    static func guide(
        for platform: TVPlatform,
        includingUnconfirmed: Bool = showsUnconfirmed
    ) -> FewerAdsGuide? {
        let guide: FewerAdsGuide
        switch platform {
        case .androidTV: guide = google
        case .samsung: guide = samsung
        case .lgWebOS: guide = lg
        default: return nil
        }
        return guide.isConfirmed || includingUnconfirmed ? guide : nil
    }

    static var showsUnconfirmed: Bool {
        #if DEBUG
        return true
        #else
        return false
        #endif
    }

    func version(named name: String?) -> Version {
        versions.first { $0.name == name }
            ?? versions.first { $0.name == defaultVersion }
            ?? versions[0]
    }

    // MARK: Google TV and Android TV

    // support.google.com/googletv/answer/13392198
    // support.google.com/androidtv/answer/10012572
    private static let google = FewerAdsGuide(
        intro: "Apps on your TV use an advertising ID to pick ads for you. Delete it, and the ads you see may be less personal.",
        versionTitle: "TV Menu",
        versionIcon: "list.bullet",
        versions: [
            Version(name: "Google TV", settings: [
                advertisingID(path: ["Settings", "Privacy", "Ads"])
            ]),
            Version(name: "Android TV", settings: [
                advertisingID(path: ["Settings", "Device Preferences", "About", "Legal information", "Ads"])
            ])
        ],
        defaultVersion: "Google TV",
        note: "You can’t turn ads off completely on Google TV or Android TV.",
        isConfirmed: true
    )

    private static func advertisingID(path: [String]) -> AdSetting {
        AdSetting(
            name: "Delete advertising ID",
            action: "Delete Advertising ID",
            detail: "Apps use it to pick ads for you",
            path: path + ["Delete advertising ID"]
        )
    }

    // MARK: Samsung

    private static let samsung = FewerAdsGuide(
        intro: viewingIntro,
        versionTitle: "TV Year",
        versionIcon: "calendar",
        versions: [
            Version(name: "2025 or newer", settings: samsungSettings(
                under: ["Settings", "All Settings", "General & Privacy", "Terms & Privacy"]
            )),
            Version(name: "2022–2024", settings: samsungSettings(
                under: [
                    "Settings", "All Settings", "General & Privacy", "Terms & Privacy",
                    "Privacy Choices", "Terms & Conditions, Privacy Policy"
                ]
            )),
            Version(name: "2019–2021", settings: samsungSettings(
                under: ["Settings", "Support", "Terms & Privacy", "Privacy Choices"]
            ))
        ],
        defaultVersion: "2022–2024",
        note: modelNote,
        isConfirmed: false
    )

    private static func samsungSettings(under path: [String]) -> [AdSetting] {
        [
            AdSetting(
                name: "Viewing Information Services",
                action: "Turn Off Viewing Information",
                detail: "Recognizes what’s on your screen",
                path: path + ["Viewing Information Services"]
            ),
            AdSetting(
                name: "Interest-Based Advertisements",
                action: "Turn Off Interest-Based Ads",
                detail: "Ads based on what you watch",
                path: path + ["Interest-Based Advertisements"]
            )
        ]
    }

    // MARK: LG

    private static let lg: FewerAdsGuide = {
        let additional = ["Settings", "All Settings", "General", "System", "Additional Settings"]
        let terms = ["Settings", "All Settings", "Support", "Privacy & Terms"]
        let homePromotion = AdSetting(
            name: "Home Promotion",
            action: "Turn Off Home Promotion",
            detail: "Promotions on the home screen",
            path: additional + ["Home Settings", "Home Promotion"]
        )

        return FewerAdsGuide(
            intro: viewingIntro,
            versionTitle: "TV Year",
            versionIcon: "calendar",
            versions: [
                Version(name: "2026", settings: [
                    livePlus(path: ["Settings", "System", "Additional Settings"]),
                    lgAgreements(path: ["Settings", "Privacy & Terms"]),
                    homePromotion
                ]),
                Version(name: "2025", settings: [
                    lgAgreements(path: terms),
                    AdSetting(
                        name: "Content Recommendation",
                        action: "Turn Off Recommendations",
                        detail: "Suggestions on the home screen",
                        path: additional + ["Home Settings", "Content Recommendation"]
                    )
                ]),
                Version(name: "2021–2024", settings: [
                    livePlus(path: additional),
                    lgAgreements(path: terms),
                    AdSetting(
                        name: "Limit AD Tracking",
                        action: "Turn On Limit AD Tracking",
                        detail: "Turn this one on, not off",
                        path: terms + ["Advertisement", "Limit AD Tracking"]
                    ),
                    homePromotion
                ])
            ],
            defaultVersion: "2021–2024",
            note: modelNote,
            isConfirmed: false
        )
    }()

    private static func livePlus(path: [String]) -> AdSetting {
        AdSetting(
            name: "Live Plus",
            action: "Turn Off Live Plus",
            detail: "Recognizes what’s on your screen",
            path: path + ["Live Plus"],
            missingNote: "Some LG TVs don’t have Live Plus at all."
        )
    }

    private static func lgAgreements(path: [String]) -> AdSetting {
        AdSetting(
            name: "User Agreements",
            action: "Turn Off Viewing Data",
            detail: "Viewing data and interest-based ads",
            path: path + ["User Agreements"],
            instruction: "Turn off Viewing Information and the ones about advertising. Leave voice on if you use voice search."
        )
    }

    private static let viewingIntro = "Turn off ads based on what you watch. You’ll still see some ads, but your TV shares less about you."
    private static let modelNote = "Menu names can differ on your model."
}

// MARK: - The list

struct FewerAdsView: View {
    let guide: FewerAdsGuide

    @Environment(AppModel.self) private var appModel
    @State private var versionName: String?

    private var version: FewerAdsGuide.Version { guide.version(named: versionName) }

    var body: some View {
        OrbitScreen(spacing: 0) {
            Text(guide.intro)
                .font(.subheadline)
                .foregroundStyle(Color.orbitSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.top, 14)
                .padding(.bottom, 18)

            OrbitGroup {
                if let device = appModel.currentDevice {
                    OrbitRow(
                        icon: "tv",
                        title: device.name,
                        detail: device.platform.brandName,
                        showsChevron: false
                    )
                    .padding(.leading, 14)
                    .padding(.trailing, 16)
                    .accessibilityElement(children: .combine)

                    OrbitRowDivider()
                }

                FewerAdsVersionMenu(guide: guide, versionName: $versionName)
            }

            OrbitGroupTitle("Change on your TV")

            OrbitGroup {
                ForEach(Array(version.settings.enumerated()), id: \.element.id) { index, setting in
                    if index > 0 { OrbitRowDivider() }

                    NavigationLink {
                        FewerAdsSteps(guide: guide, versionName: $versionName, index: index)
                    } label: {
                        OrbitRow(
                            symbol: .number(index + 1),
                            title: setting.name,
                            detail: setting.detail
                        )
                    }
                    .buttonStyle(OrbitRowButtonStyle())
                }
            }

            Text(guide.note)
                .font(.footnote)
                .foregroundStyle(Color.orbitSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
        } footer: {
            NavigationLink("Start") {
                FewerAdsSteps(guide: guide, versionName: $versionName, index: 0)
            }
            .buttonStyle(OrbitPrimaryButtonStyle())
        }
        .navigationTitle("Fewer Ads")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct FewerAdsVersionMenu: View {
    let guide: FewerAdsGuide
    @Binding var versionName: String?
    var title: String?

    var body: some View {
        Menu {
            Picker(
                guide.versionTitle,
                selection: Binding(
                    get: { guide.version(named: versionName).name },
                    set: {
                        versionName = $0
                        Haptics.shared.play(.selection)
                    }
                )
            ) {
                ForEach(guide.versions) { Text($0.name).tag($0.name) }
            }
        } label: {
            OrbitRow(
                icon: guide.versionIcon,
                title: title ?? guide.versionTitle,
                detail: guide.version(named: versionName).name,
                chevron: "chevron.up.chevron.down"
            )
        }
        .buttonStyle(OrbitRowButtonStyle())
    }
}

// MARK: - One step at a time

/// Where a setting is, with the remote's own keys under it.
private struct FewerAdsSteps: View {
    let guide: FewerAdsGuide
    @Binding var versionName: String?
    @State var index: Int

    @Environment(AppModel.self) private var appModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var showMissing = false
    @State private var controlError: String?
    @AccessibilityFocusState private var titleIsFocused: Bool

    private var settings: [AdSetting] { guide.version(named: versionName).settings }
    private var isDone: Bool { index >= settings.count }

    var body: some View {
        Group {
            if isDone {
                done
            } else {
                step(settings[index])
            }
        }
        .navigationTitle(isDone ? "" : "\(index + 1) of \(settings.count)")
        .navigationBarTitleDisplayMode(.inline)
        .animation(OrbitMotion.fade, value: index)
        .animation(OrbitMotion.fade, value: appModel.connectionState)
        .onChange(of: appModel.controlFailureCount) { _, _ in
            controlError = appModel.lastControlError
        }
        .onChange(of: appModel.lastControlError) { _, error in
            if error == nil { controlError = nil }
        }
        .onChange(of: versionName) { old, _ in
            keepPlace(from: guide.version(named: old).settings)
        }
        .onDisappear { appModel.releaseAllNativeHolds() }
    }

    private func step(_ setting: AdSetting) -> some View {
        let isSmall = OrbitLayout.isSmallPhone
        let isLarge = dynamicTypeSize.isAccessibilitySize
        // Leaves room for the instruction on an iPhone SE.
        let padWidth: CGFloat = isSmall ? (setting.instruction == nil ? 208 : 192) : 280

        return OrbitScreen(spacing: isSmall ? 8 : 12, fillsHeight: true) {
            VStack(spacing: 8) {
                Text(setting.action)
                    .font(isSmall ? .title2.bold() : .title.bold())
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityFocused($titleIsFocused)

                pathText(setting.path)
                    .font(.subheadline)
                    .foregroundStyle(Color.orbitSecondary)
                    .accessibilityLabel(setting.path.joined(separator: ", "))

                if let instruction = setting.instruction {
                    Text(instruction)
                        .font(.footnote)
                        .foregroundStyle(Color.orbitSecondary)
                }
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, isSmall ? 0 : 12)

            ConnectionStatusBar()

            if let controlError, controlsEnabled {
                OrbitErrorText(controlError, font: .footnote)
            }

            Spacer(minLength: 0)

            DPadView(onCommand: { press($0, isRepeat: $1) }, onHold: holdHandler)
                .frame(maxWidth: padWidth)
                .modifier(RemoteControlsEnabled(isEnabled: controlsEnabled))

            Spacer(minLength: 0)

            // Stacked when the text is very large, as on the remote.
            let keys = isLarge
                ? AnyLayout(VStackLayout(spacing: 12))
                : AnyLayout(HStackLayout(spacing: 12))

            keys {
                Button { press(.back) } label: {
                    Label("Back", systemImage: "arrow.uturn.backward")
                }
                Button { press(.home) } label: {
                    Label("Home", systemImage: "house")
                }
            }
            .buttonStyle(OrbitSecondaryButtonStyle(height: isSmall ? 48 : OrbitLayout.keyHeight))
            .modifier(RemoteControlsEnabled(isEnabled: controlsEnabled))
        } footer: {
            Button("Can’t find it?") { showMissing = true }
                .buttonStyle(QuietButtonStyle())
                .padding(.vertical, -4)

            Button("Next", action: next)
                .buttonStyle(OrbitPrimaryButtonStyle())
        }
        .sheet(isPresented: $showMissing) {
            FewerAdsMissingSheet(
                guide: guide,
                versionName: $versionName,
                setting: setting,
                nextName: index + 1 < settings.count ? settings[index + 1].name : nil,
                onSkip: next
            )
        }
    }

    private var done: some View {
        OrbitScreen(spacing: 0, fillsHeight: true) {
            Spacer(minLength: 0)
            OrbitHero(
                title: "All Done",
                message: "You’ll still see some ads. After a TV update, check these settings again.",
                systemImage: "checkmark"
            )
            Spacer(minLength: 0)
        } footer: {
            Button("Done") { dismiss() }
                .buttonStyle(OrbitPrimaryButtonStyle())
        }
    }

    /// "Settings › Privacy › Ads", with the setting itself in black.
    private func pathText(_ path: [String]) -> Text {
        // Keeps each menu name on one line, unless the text is very large.
        let names = dynamicTypeSize.isAccessibilitySize
            ? path
            : path.map { $0.replacingOccurrences(of: " ", with: "\u{00A0}") }
        let menus = names.dropLast().map { $0 + " › " }.joined()
        return Text(menus)
            + Text(names.last ?? "").fontWeight(.semibold).foregroundStyle(Color.primary)
    }

    private var controlsEnabled: Bool {
        appModel.connectionState == .connected || appModel.connectionState == .off
    }

    private var holdHandler: RemoteHold? {
        guard appModel.supportsNativeRemoteHold else { return nil }
        return { appModel.nativeHold($0, token: $1, pressed: $2) }
    }

    private func press(_ command: RemoteCommand, isRepeat: Bool = false) {
        guard appModel.send(command, isRepeat: isRepeat), !isRepeat else { return }
        Haptics.shared.play(command == .select ? .confirm : .key)
    }

    private func next() {
        Haptics.shared.play(.key)
        controlError = nil
        index += 1
        titleIsFocused = true
    }

    /// Another year lists other settings. Stay on the same one if it has it.
    private func keepPlace(from old: [AdSetting]) {
        index = FewerAdsProgress.index(after: index, from: old, to: settings)
    }
}

enum FewerAdsProgress {
    static func index(after index: Int, from old: [AdSetting], to new: [AdSetting]) -> Int {
        guard old.indices.contains(index) else { return 0 }
        return new.firstIndex { $0.name == old[index].name } ?? 0
    }
}

private struct FewerAdsMissingSheet: View {
    let guide: FewerAdsGuide
    @Binding var versionName: String?
    let setting: AdSetting
    let nextName: String?
    let onSkip: () -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            OrbitPage {
                Text(["Menus change with the model and after TV updates.", setting.missingNote]
                    .compactMap { $0 }
                    .joined(separator: " "))
                    .font(.subheadline)
                    .foregroundStyle(Color.orbitSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 18)

                OrbitGroup {
                    FewerAdsVersionMenu(
                        guide: guide,
                        versionName: Binding(
                            get: { versionName },
                            set: {
                                versionName = $0
                                dismiss()
                            }
                        ),
                        title: "Change \(guide.versionTitle)"
                    )

                    OrbitRowDivider()

                    Button {
                        dismiss()
                        onSkip()
                    } label: {
                        OrbitRow(
                            icon: "forward.end",
                            title: "Skip This One",
                            detail: nextName.map { "Go to \($0)" } ?? "Finish"
                        )
                    }
                    .buttonStyle(OrbitRowButtonStyle())
                }
            }
            .navigationTitle("Can’t Find It?")
            .toolbar {
                OrbitBarItem(placement: .topBarLeading) {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .accessibilityLabel("Close")
                }
            }
        }
        .tint(.primary)
        .presentationDetents([.medium, .large])
    }
}

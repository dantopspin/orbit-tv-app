import SwiftUI
import UIKit

// The shared pieces of Orbit's setup screens. Rules they follow:
// a capsule can be tapped, plain text with a small round badge cannot,
// and each screen has at most one black main action.

enum OrbitLayout {
    static let margin: CGFloat = 24
    static let keyHeight: CGFloat = 56

    /// iPhone SE sized screens get smaller badges, titles and gaps.
    @MainActor
    static var isSmallPhone: Bool { screenHeight < 700 }

    /// Plus and Pro Max sized screens have room for taller rows.
    @MainActor
    static var isTallPhone: Bool { screenHeight >= 900 }

    @MainActor
    private static var screenHeight: CGFloat { UIScreen.main.bounds.height }

    // Every screen starts at one of these two heights, so a title never
    // moves when a screen changes or the next one opens.

    /// Above the icon and title of a screen like Find Your TV. Grows
    /// with the phone, so tall ones don't keep all the room at the end.
    @MainActor
    static var heroTop: CGFloat {
        max(16, (screenHeight - 780) / 2)
    }

    /// Above the first group of a screen with its title in the bar.
    static let listTop: CGFloat = 16

    /// Between two groups of rows without a title.
    @MainActor
    static var groupGap: CGFloat { isSmallPhone ? 16 : 24 }

    /// Around the content of a card such as the plan in Settings.
    @MainActor
    static var cardPadding: CGFloat { isTallPhone ? 20 : 16 }

    @MainActor
    static var rowHeight: CGFloat { isTallPhone ? 56 : 52 }

    /// A row with a second line.
    @MainActor
    static var detailRowHeight: CGFloat { isTallPhone ? 64 : 60 }
}

/// A scrolling column with its main actions held at the bottom. At
/// accessibility text sizes the actions scroll with the content, so
/// they never cover it.
struct OrbitScreen<Content: View, Footer: View>: View {
    var spacing: CGFloat = OrbitLayout.isSmallPhone ? 20 : 32
    /// Stretches the column to the actions, so its spacers share the
    /// spare room instead of leaving one big gap.
    var fillsHeight = false
    @ViewBuilder let content: () -> Content
    @ViewBuilder let footer: () -> Footer

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let pinsFooter = !dynamicTypeSize.isAccessibilitySize

        Group {
            if fillsHeight {
                GeometryReader { proxy in
                    scroll(minHeight: proxy.size.height, pinsFooter: pinsFooter)
                }
            } else {
                scroll(minHeight: nil, pinsFooter: pinsFooter)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if pinsFooter {
                VStack(spacing: 10) {
                    footer()
                }
                .padding(.horizontal, OrbitLayout.margin)
                .padding(.top, 8)
                .padding(.bottom, OrbitLayout.isSmallPhone ? 16 : 4)
                .frame(maxWidth: .infinity)
                .background(Color.orbitBackground)
            }
        }
        .background(Color.orbitBackground.ignoresSafeArea())
    }

    private func scroll(minHeight: CGFloat?, pinsFooter: Bool) -> some View {
        ScrollView {
            VStack(spacing: spacing) {
                content()

                if !pinsFooter {
                    VStack(spacing: 10) {
                        footer()
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, OrbitLayout.margin)
            .padding(.bottom, fillsHeight ? 8 : 16)
            .frame(minHeight: minHeight, alignment: .top)
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}

struct OrbitBadge: View {
    enum Symbol {
        case icon(String)
        case number(Int)
    }

    let symbol: Symbol
    var size: CGFloat = 40
    var fill: Color = .orbitSurface

    var body: some View {
        Group {
            switch symbol {
            case .icon(let name):
                Image(systemName: name)
                    .symbolRenderingMode(.monochrome)
                    .font(.system(size: size * 0.4, weight: .medium))
            case .number(let number):
                Text(number, format: .number)
                    .font(.system(size: size * 0.42, weight: .semibold))
            }
        }
        .frame(width: size, height: size)
        .background(Circle().fill(fill))
        .accessibilityHidden(true)
    }
}

/// One title and one short line: what this screen is about.
struct OrbitHero: View {
    let title: String
    let message: String
    var systemImage: String? = "tv"
    /// False under a picture, which then sets where the screen starts.
    var startsScreen = true

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let isSmall = OrbitLayout.isSmallPhone

        VStack(spacing: isSmall ? 10 : 20) {
            if let systemImage {
                OrbitBadge(symbol: .icon(systemImage), size: isSmall ? 64 : 96)
            }

            VStack(spacing: 8) {
                Text(title)
                    .font(isSmall ? .title.bold() : .largeTitle.bold())
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    .minimumScaleFactor(0.7)
                    .accessibilityAddTraits(.isHeader)

                Text(message)
                    .foregroundStyle(Color.orbitSecondary)
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, top)
    }

    private var top: CGFloat {
        startsScreen ? OrbitLayout.heroTop : 16
    }
}

/// The facts under a title: lined up with each other, centered as a group.
struct OrbitFactList<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: OrbitLayout.isSmallPhone ? 12 : 20) {
            content()
        }
    }
}

/// A tip or a step, in an `OrbitFactList`. Never tappable.
struct OrbitFact: View {
    let symbol: OrbitBadge.Symbol
    let title: String
    let detail: String

    var body: some View {
        HStack(spacing: 14) {
            OrbitBadge(symbol: symbol)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.headline)
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(Color.orbitSecondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 8)
        .accessibilityElement(children: .combine)
    }
}

/// The label of a tappable TV capsule. Prominent is the black one.
struct OrbitTVRow: View {
    enum Accessory {
        case chevron, reconnect, spinner
    }

    let title: String
    let subtitle: String
    var accessory: Accessory = .chevron
    var isProminent = false
    /// A word that matters before tapping, such as "Beta".
    var tag: String?

    var body: some View {
        let ink = isProminent ? Color(uiColor: .systemBackground) : .primary

        HStack(spacing: 12) {
            OrbitBadge(
                symbol: .icon("tv"),
                fill: isProminent ? ink.opacity(0.16) : .orbitBadge
            )

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.headline)
                Text(subtitle)
                    .font(.footnote)
                    .foregroundStyle(isProminent ? ink.opacity(0.78) : .orbitSecondary)
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)

            if let tag, accessory != .spinner {
                Text(tag)
                    .font(.footnote.weight(.semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Color.orbitBadge))
            }

            switch accessory {
            case .chevron:
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(isProminent ? ink : .orbitSecondary)
            case .reconnect:
                Image(systemName: "arrow.clockwise")
                    .font(.body.weight(.semibold))
            case .spinner:
                ProgressView()
                    .tint(ink)
            }
        }
        .foregroundStyle(ink)
        .padding(.leading, 14)
        .padding(.trailing, 22)
        .padding(.vertical, 12)
        .frame(minHeight: 68)
        .background(
            RoundedRectangle(cornerRadius: 34, style: .continuous)
                .fill(isProminent ? Color.primary : .orbitSurface)
        )
        .contentShape(Rectangle())
    }
}

struct OrbitStatus: View {
    let text: String

    var body: some View {
        HStack(spacing: 10) {
            ProgressView()
            Text(text)
                .font(.subheadline)
                .foregroundStyle(Color.orbitSecondary)
        }
        .frame(maxWidth: .infinity, minHeight: 48)
        .accessibilityElement(children: .combine)
    }
}

/// Why something failed, right under the thing that failed.
struct OrbitErrorText: View {
    let text: String
    var font: Font

    init(_ text: String, font: Font = .subheadline) {
        self.text = text
        self.font = font
    }

    var body: some View {
        Text(text)
            .font(font)
            .foregroundStyle(Color.orbitError)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity)
    }
}

struct OrbitSecondaryButtonStyle: ButtonStyle {
    var height: CGFloat = OrbitLayout.keyHeight
    var fillsWidth = true
    var ink: Color = .primary

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(ink)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
            .frame(maxWidth: fillsWidth ? .infinity : nil, minHeight: height)
            .background(Capsule().fill(Color.orbitSurface))
            .contentShape(Capsule())
            .orbitPressed(configuration.isPressed, cornerRadius: height / 2)
    }
}

/// A gray capsule or circle in the top bar, the same on every iOS.
struct OrbitBarItem<Label: View>: ToolbarContent {
    let placement: ToolbarItemPlacement
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    var body: some ToolbarContent {
        // Xcode 16, which CI uses, doesn't know the iOS 26 call.
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            ToolbarItem(placement: placement) { button }
                .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: placement) { button }
        }
        #else
        ToolbarItem(placement: placement) { button }
        #endif
    }

    private var button: some View {
        Button(action: action) {
            label()
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(minWidth: 44, minHeight: 44)
                .background(Capsule().fill(Color.orbitSurface))
                .contentShape(Capsule())
        }
        .buttonStyle(OrbitPressStyle(cornerRadius: 22))
    }
}

// MARK: - Grouped rows

/// A rounded group of rows. Put an `OrbitRowDivider` between them.
struct OrbitGroup<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 26, style: .continuous)

        VStack(spacing: 0) {
            content()
        }
        .background(shape.fill(Color.orbitSurface))
        .clipShape(shape)
    }
}

struct OrbitRowDivider: View {
    /// Lines up with the text beside a row's icon.
    var leading: CGFloat = 62

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Rectangle()
            .fill(Color.orbitBadge)
            .frame(height: 1)
            .padding(.leading, dynamicTypeSize.isAccessibilitySize ? 14 : leading)
            .accessibilityHidden(true)
    }
}

/// The label of a row: an icon, what it is, and what it does.
struct OrbitRow: View {
    let symbol: OrbitBadge.Symbol
    let title: String
    var detail: String?
    var isPro = false
    /// False inside a Toggle, which brings its own switch.
    var showsChevron = true
    var chevron = "chevron.right"

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(
        symbol: OrbitBadge.Symbol,
        title: String,
        detail: String? = nil,
        isPro: Bool = false,
        showsChevron: Bool = true,
        chevron: String = "chevron.right"
    ) {
        self.symbol = symbol
        self.title = title
        self.detail = detail
        self.isPro = isPro
        self.showsChevron = showsChevron
        self.chevron = chevron
    }

    init(
        icon: String,
        title: String,
        detail: String? = nil,
        isPro: Bool = false,
        showsChevron: Bool = true,
        chevron: String = "chevron.right"
    ) {
        self.init(
            symbol: .icon(icon),
            title: title,
            detail: detail,
            isPro: isPro,
            showsChevron: showsChevron,
            chevron: chevron
        )
    }

    var body: some View {
        // The words need the whole width at accessibility sizes.
        let isLarge = dynamicTypeSize.isAccessibilitySize

        HStack(spacing: 12) {
            if !isLarge {
                OrbitBadge(symbol: symbol, size: 36, fill: .orbitBadge)
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(detail == nil ? .body.weight(.medium) : .headline)
                if let detail {
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(Color.orbitSecondary)
                }
                if isLarge {
                    badgeText
                }
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)

            if !isLarge {
                badgeText
            }

            if showsChevron {
                Image(systemName: chevron)
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(Color.orbitSecondary)
                    .accessibilityHidden(true)
            }
        }
        .foregroundStyle(.primary)
        .padding(.vertical, 8)
        .frame(minHeight: detail == nil ? OrbitLayout.rowHeight : OrbitLayout.detailRowHeight)
        .padding(.leading, showsChevron ? 14 : 0)
        .padding(.trailing, showsChevron ? 16 : 0)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var badgeText: some View {
        if isPro {
            OrbitProTag()
        }
    }
}

/// Marks something that needs Orbit Pro.
struct OrbitProTag: View {
    var body: some View {
        Text("Pro")
            .font(.footnote.weight(.semibold))
            .padding(.horizontal, 9)
            .padding(.vertical, 3)
            .background(Capsule().fill(Color.orbitBadge))
    }
}

/// A name on the left and its value on the right. Without a value, a
/// button row shows that it needs Pro.
struct OrbitValueRow: View {
    let title: String
    let value: String?
    var isButton = false

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            : AnyLayout(HStackLayout(spacing: 12))

        HStack(spacing: 10) {
            layout {
                Text(title)
                    .font(.body.weight(.medium))
                    .fixedSize()
                    .frame(maxWidth: .infinity, alignment: .leading)

                if let value {
                    Text(value)
                        .foregroundStyle(Color.orbitSecondary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                        .layoutPriority(1)
                } else {
                    OrbitProTag()
                }
            }

            if isButton {
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(Color.orbitSecondary)
                    .accessibilityHidden(true)
            }
        }
        .foregroundStyle(.primary)
        .padding(.leading, 18)
        .padding(.trailing, isButton ? 16 : 18)
        .padding(.vertical, 8)
        .frame(minHeight: OrbitLayout.rowHeight)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

struct OrbitToggleRow: View {
    let icon: String
    let title: String
    let detail: String
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            OrbitRow(icon: icon, title: title, detail: detail, showsChevron: false)
        }
        .tint(.green)
        .padding(.leading, 14)
        .padding(.trailing, 16)
    }
}

/// A row inside a group darkens in place; it doesn't shrink.
struct OrbitRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Color.primary.opacity(configuration.isPressed ? 0.08 : 0))
    }
}

/// The small gray title above a group.
struct OrbitGroupTitle: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Color.orbitSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.top, 20)
            .padding(.bottom, 8)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A scrolling page of groups or text, without a main action.
struct OrbitPage<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, OrbitLayout.margin)
            .padding(.top, OrbitLayout.listTop)
            .padding(.bottom, 24)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Color.orbitBackground.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
    }
}

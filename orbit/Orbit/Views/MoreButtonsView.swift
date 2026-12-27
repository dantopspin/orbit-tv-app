import SwiftUI

/// The apps starred for this TV, one tap away on the remote.
struct FavoriteAppsRow: View {
    let apps: [RemoteFavorite]
    let onOpen: (RemoteFavorite) -> Void

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(apps) { app in
                    Button {
                        onOpen(app)
                    } label: {
                        Text(app.name)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                            .padding(.horizontal, 16)
                            .frame(minWidth: 44, minHeight: 44)
                            .background(Capsule().fill(Color.orbitSurface))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(OrbitPressStyle(cornerRadius: 22))
                    .accessibilityHint("Opens the app on your TV")
                }
            }
            // On the row inside: on the scroll view it would hide the apps
            // from VoiceOver.
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Favorite apps")
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        // The row scrolls to the edges of the screen, not of the column.
        .contentMargins(.horizontal, OrbitLayout.margin, for: .scrollContent)
        .padding(.horizontal, -OrbitLayout.margin)
        .fixedSize(horizontal: false, vertical: true)
        .foregroundStyle(.primary)
    }
}

/// The buttons a remote needs less often: Menu, Guide, Info, the numbers
/// and the channels.
struct MoreButtonsSheet: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var controlError: String?

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 12), count: 3)
    private var isSmall: Bool { OrbitLayout.isSmallPhone }
    private var keyHeight: CGFloat { isSmall ? 48 : OrbitLayout.keyHeight }
    private var spacing: CGFloat { isSmall ? 8 : 12 }

    /// Title, tools, four rows of keys and the gaps around them.
    private var height: CGFloat {
        20 + 44 + keyHeight * 5 + spacing * 5 + 12
    }

    private var isReady: Bool {
        appModel.connectionState == .connected || appModel.connectionState == .off
    }

    /// What is wrong, in the place of the title so the keys don't move.
    private var problem: String? {
        isReady ? controlError : appModel.connectionState.label
    }

    var body: some View {
        ScrollView {
            VStack(spacing: spacing) {
                header

                Group {
                    KeyCapsule(height: keyHeight) {
                        toolKey("Menu", icon: "line.3.horizontal", command: .menu)
                        toolKey("Guide", icon: "tablecells", command: .guide)
                        toolKey("Info", icon: "info.circle", command: .info)
                    }

                    LazyVGrid(columns: columns, spacing: spacing) {
                        ForEach(RemoteCommand.digits.dropLast(), id: \.self, content: numberKey)
                        channelKey(.channelDown, name: "Channel Down", icon: "chevron.down")
                        numberKey(.digit0)
                        channelKey(.channelUp, name: "Channel Up", icon: "chevron.up")
                    }
                }
                .modifier(RemoteControlsEnabled(isEnabled: isReady))
            }
            .padding(.horizontal, OrbitLayout.margin)
            .padding(.top, 20)
            .padding(.bottom, 12)
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
        .presentationDetents(dynamicTypeSize.isAccessibilitySize ? [.large] : [.height(height)])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color.orbitBackground)
        .onChange(of: appModel.controlFailureCount) { _, _ in
            controlError = appModel.lastControlError
            if let controlError {
                UIAccessibility.post(notification: .announcement, argument: controlError)
            }
        }
        .onChange(of: appModel.lastControlError) { _, error in
            if error == nil { controlError = nil }
        }
        .onDisappear { appModel.releaseAllNativeHolds() }
    }

    private var header: some View {
        HStack(spacing: 12) {
            if let problem {
                Text(problem)
                    .font(.subheadline)
                    .foregroundStyle(isReady ? Color.orbitError : .orbitSecondary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                    .minimumScaleFactor(0.8)
            } else {
                Text("More Buttons")
                    .font(.title3.bold())
                    .accessibilityAddTraits(.isHeader)
            }

            Spacer(minLength: 0)

            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(Color.orbitSurface))
                    .contentShape(Circle())
            }
            .buttonStyle(OrbitPressStyle(cornerRadius: 22))
            .foregroundStyle(.primary)
            .accessibilityLabel("Close")
        }
        .frame(minHeight: 44)
    }

    private func toolKey(_ title: String, icon: String, command: RemoteCommand) -> some View {
        Button {
            press(command)
        } label: {
            VStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 17, weight: .medium))
                    .frame(height: 20)
                Text(title)
                    .font(.caption2.weight(.semibold))
            }
            .frame(maxWidth: .infinity, minHeight: keyHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(OrbitPressStyle(cornerRadius: 0))
    }

    private func numberKey(_ command: RemoteCommand) -> some View {
        Button {
            press(command)
        } label: {
            keyFace {
                Text(verbatim: "\(command.digit ?? 0)")
                    .font(.title2.weight(.semibold))
            }
        }
        .buttonStyle(OrbitPressStyle(cornerRadius: keyHeight / 2))
        .foregroundStyle(.primary)
    }

    /// Holding it keeps changing channels, like the volume keys.
    private func channelKey(_ command: RemoteCommand, name: String, icon: String) -> some View {
        RepeatableRemoteButton(
            pressShape: AnyShape(Capsule()),
            action: { press(command, isRepeat: $0) },
            hold: holdHandler.map { hold in { hold(command, $0, $1) } }
        ) {
            keyFace {
                HStack(spacing: 6) {
                    Image(systemName: icon)
                        .font(.system(size: 15, weight: .bold))
                    Text("CH")
                        .font(.body.weight(.semibold))
                }
            }
        }
        .foregroundStyle(.primary)
        .accessibilityLabel(name)
    }

    private func keyFace<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .frame(maxWidth: .infinity, minHeight: keyHeight)
            .background(Capsule().fill(Color.orbitSurface))
            .contentShape(Capsule())
    }

    private var holdHandler: RemoteHold? {
        guard appModel.supportsNativeRemoteHold else { return nil }
        return { appModel.nativeHold($0, token: $1, pressed: $2) }
    }

    private func press(_ command: RemoteCommand, isRepeat: Bool = false) {
        guard appModel.send(command, isRepeat: isRepeat), !isRepeat else { return }
        Haptics.shared.play(.key)
    }
}

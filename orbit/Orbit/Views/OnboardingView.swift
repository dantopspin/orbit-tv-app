import SwiftUI

/// Two screens: what Orbit is, then what iPhone is about to ask.
/// Finishing opens Find TV, which triggers the Local Network question.
struct OnboardingFlowView: View {
    @AppStorage(AppSettings.Keys.onboardingCompleted) private var onboardingCompleted = false
    @AppStorage(AppSettings.Keys.tvSetupDeferred) private var tvSetupDeferred = true
    @State private var showConnect = false

    var body: some View {
        NavigationStack {
            WelcomeScreen {
                Haptics.shared.play(.key)
                showConnect = true
            }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(isPresented: $showConnect) {
                ConnectScreen {
                    Haptics.shared.play(.key)
                    tvSetupDeferred = false
                    onboardingCompleted = true
                }
            }
        }
        .tint(.primary)
    }
}

private struct WelcomeScreen: View {
    let onContinue: () -> Void

    var body: some View {
        OrbitScreen(spacing: 0, fillsHeight: true) {
            SetupIntro(
                title: "Welcome to Orbit",
                message: "Your TV remote, on your iPhone."
            ) {
                RemotePicture()
            } facts: {
                OrbitFact(
                    symbol: .icon("dpad"),
                    title: "Arrows, volume and power",
                    detail: "Free for one TV",
                    fillsWidth: false
                )
                OrbitFact(
                    symbol: .icon("person"),
                    title: "No account",
                    detail: "Nothing to sign up for",
                    fillsWidth: false
                )
                OrbitFact(
                    symbol: .icon("wifi"),
                    title: "Stays on your Wi-Fi",
                    detail: "Commands go straight to your TV",
                    fillsWidth: false
                )
            }
            .padding(.top, OrbitLayout.isSmallPhone ? 0 : 8)

            Spacer(minLength: 0)
        } footer: {
            Button("Get Started", action: onContinue)
                .buttonStyle(OrbitPrimaryButtonStyle())
        }
    }
}

private struct ConnectScreen: View {
    let onContinue: () -> Void

    var body: some View {
        OrbitScreen(spacing: 0, fillsHeight: true) {
            Spacer(minLength: 0)

            SetupIntro(
                title: "Connect Your TV",
                message: "Three things and you’re ready."
            ) {
                ConnectionPicture()
            } facts: {
                OrbitFact(
                    symbol: .number(1),
                    title: "Turn on your TV",
                    detail: "Samsung, LG, Google TV or Android TV",
                    fillsWidth: false
                )
                OrbitFact(
                    symbol: .number(2),
                    title: "Use the same Wi-Fi",
                    detail: "For both your iPhone and your TV",
                    fillsWidth: false
                )
                OrbitFact(
                    symbol: .number(3),
                    title: "Tap Allow when iPhone asks",
                    detail: "That’s how Orbit finds your TV",
                    fillsWidth: false
                )
            }

            Spacer(minLength: 0)
        } footer: {
            Button("Find My TV", action: onContinue)
                .buttonStyle(OrbitPrimaryButtonStyle())
        }
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// A picture, a title and a short centered list. The picture only
/// decorates, so it makes way for the words at accessibility sizes.
private struct SetupIntro<Picture: View, Facts: View>: View {
    let title: String
    let message: String
    @ViewBuilder let picture: () -> Picture
    @ViewBuilder let facts: () -> Facts

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let isSmall = OrbitLayout.isSmallPhone

        VStack(spacing: isSmall ? 20 : 32) {
            VStack(spacing: isSmall ? 0 : 16) {
                if !dynamicTypeSize.isAccessibilitySize {
                    picture()
                        .accessibilityHidden(true)
                }

                OrbitHero(title: title, message: message, systemImage: nil)
            }

            VStack(alignment: .leading, spacing: isSmall ? 12 : 20) {
                facts()
            }
        }
    }
}

// MARK: - Pictures

/// The top of the real remote, fading out at the bottom.
private struct RemotePicture: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// Shorter at the largest regular text sizes, so the list below
    /// still fits above the button.
    private var visibleHeight: CGFloat {
        if dynamicTypeSize >= .xxLarge {
            return OrbitLayout.isSmallPhone ? 180 : 250
        }
        if OrbitLayout.isSmallPhone { return 290 }
        return UIScreen.main.bounds.height < 900 ? 340 : 390
    }

    private var scale: CGFloat {
        OrbitLayout.isSmallPhone ? 0.88 : 1
    }

    var body: some View {
        Canvas { context, _ in
            context.scaleBy(x: scale, y: scale)

            func fill(_ rect: CGRect, radius: CGFloat, _ color: Color) {
                context.fill(
                    Path(roundedRect: rect, cornerRadius: radius, style: .continuous),
                    with: .color(color)
                )
            }

            func circle(x: CGFloat, y: CGFloat, radius: CGFloat, _ color: Color) {
                context.fill(
                    Path(ellipseIn: CGRect(
                        x: x - radius,
                        y: y - radius,
                        width: radius * 2,
                        height: radius * 2
                    )),
                    with: .color(color)
                )
            }

            func symbol(_ name: String, x: CGFloat, y: CGFloat, size: CGFloat, _ color: Color) {
                context.draw(
                    Text(Image(systemName: name))
                        .font(.system(size: size, weight: .bold))
                        .foregroundStyle(color),
                    at: CGPoint(x: x, y: y)
                )
            }

            fill(CGRect(x: 0, y: 0, width: 260, height: 480), radius: 44, .orbitPictureFrame)
            fill(CGRect(x: 8, y: 8, width: 244, height: 480), radius: 37, .orbitBackground)

            fill(CGRect(x: 24, y: 28, width: 150, height: 36), radius: 18, .orbitSurface)
            circle(x: 42, y: 46, radius: 4.5, .orbitConnected)
            context.draw(
                Text("Living Room")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.primary),
                at: CGPoint(x: 56, y: 46),
                anchor: .leading
            )
            circle(x: 218, y: 46, radius: 18, .orbitSurface)
            symbol("power", x: 218, y: 46, size: 16, .orbitPower)

            circle(x: 130, y: 168, radius: 88, .orbitSurface)
            circle(x: 130, y: 168, radius: 38, .orbitBadge)
            circle(x: 130, y: 168, radius: 31, .primary)
            context.draw(
                Text("OK")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(Color(uiColor: .systemBackground)),
                at: CGPoint(x: 130, y: 168)
            )
            symbol("chevron.up", x: 130, y: 103, size: 17, .primary)
            symbol("chevron.down", x: 130, y: 233, size: 17, .primary)
            symbol("chevron.left", x: 65, y: 168, size: 17, .primary)
            symbol("chevron.right", x: 195, y: 168, size: 17, .primary)

            // The second row only where there is room to see it.
            for y in visibleHeight > 340 ? [272.0, 326.0] : [272.0] {
                fill(CGRect(x: 24, y: y, width: 102, height: 44), radius: 22, .orbitSurface)
                fill(CGRect(x: 134, y: y, width: 102, height: 44), radius: 22, .orbitSurface)
            }
        }
        .frame(width: 260 * scale, height: visibleHeight * scale)
        .mask(
            LinearGradient(
                stops: [
                    .init(color: .black, location: 0.78),
                    .init(color: .clear, location: 1)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        )
    }
}

/// An iPhone and a TV on the same network.
private struct ConnectionPicture: View {
    private let scale: CGFloat = OrbitLayout.isSmallPhone ? 0.9 : 1.2

    var body: some View {
        Canvas { context, _ in
            context.scaleBy(x: scale, y: scale)

            func fill(_ rect: CGRect, radius: CGFloat, _ color: Color) {
                context.fill(
                    Path(roundedRect: rect, cornerRadius: radius, style: .continuous),
                    with: .color(color)
                )
            }

            let screen = Color(uiColor: .systemBackground)

            fill(CGRect(x: 0, y: 30, width: 52, height: 98), radius: 13, .primary)
            fill(CGRect(x: 19, y: 37, width: 14, height: 4), radius: 2, screen)

            for x in [70.0, 86.0, 102.0] {
                fill(CGRect(x: x, y: 75, width: 8, height: 8), radius: 4, .orbitSecondary)
            }

            fill(CGRect(x: 128, y: 14, width: 152, height: 96), radius: 12, .primary)
            fill(CGRect(x: 180, y: 118, width: 48, height: 6), radius: 3, .primary)
            fill(CGRect(x: 146, y: 62, width: 34, height: 30), radius: 7, screen)
            fill(CGRect(x: 187, y: 62, width: 34, height: 30), radius: 7, screen.opacity(0.35))
            fill(CGRect(x: 228, y: 62, width: 34, height: 30), radius: 7, screen.opacity(0.35))
        }
        .frame(width: 280 * scale, height: 128 * scale)
    }
}

private extension Color {
    static let orbitPictureFrame = Color(uiColor: UIColor {
        $0.userInterfaceStyle == .dark
            ? UIColor(red: 0.23, green: 0.23, blue: 0.24, alpha: 1)
            : .black
    })
}

struct OrbitMark: View {
    var size: CGFloat = 92

    var body: some View {
        Canvas { context, canvasSize in
            let diameter = min(
                canvasSize.width,
                canvasSize.height
            )
            let center = CGPoint(
                x: canvasSize.width / 2,
                y: canvasSize.height / 2
            )
            let orbitRadius = diameter * 0.42
            let orbitWidth = diameter * 0.155
            let centerDiameter = diameter * 0.335

            let centerRect = CGRect(
                x: center.x - centerDiameter / 2,
                y: center.y - centerDiameter / 2,
                width: centerDiameter,
                height: centerDiameter
            )

            context.fill(
                Path(ellipseIn: centerRect),
                with: .color(.primary)
            )

            for quarterTurn in 0..<4 {
                var segment = Path()
                let rotation = Double(
                    quarterTurn * 90
                )

                segment.addArc(
                    center: center,
                    radius: orbitRadius,
                    startAngle: .degrees(
                        -119 + rotation
                    ),
                    endAngle: .degrees(
                        -61 + rotation
                    ),
                    clockwise: false
                )

                context.stroke(
                    segment,
                    with: .color(.primary),
                    style: StrokeStyle(
                        lineWidth: orbitWidth,
                        lineCap: .round
                    )
                )
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

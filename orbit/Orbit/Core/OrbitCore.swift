import Foundation
import SwiftUI
import UIKit
import Security
import OSLog
import MetricKit

final class OrbitDiagnostics: NSObject,
    MXMetricManagerSubscriber {
    // App, purchase and adapter call sites are main-actor isolated.
    // MetricKit callbacks remain nonisolated and only read the immutable logger.
    @MainActor static let shared = OrbitDiagnostics()

    private let logger = Logger(
        subsystem: "com.dantopspin.orbitremote",
        category: "Orbit"
    )

    private override init() {
        super.init()
        MXMetricManager.shared.add(self)
    }

    deinit {
        MXMetricManager.shared.remove(self)
    }

    func recordConnectionFailure(
        _ error: Error
    ) {
        let category: String

        if let controlError = error as? TVControlError {
            switch controlError {
            case .unsupported:
                category = "unsupported"
            case .unreachable:
                category = "unreachable"
            case .transport:
                category = "transport"
            case .otherDevice:
                category = "other_device"
            case .permissionDenied:
                category = "permission_denied"
            case .rejected(let status, _):
                category = status.map {
                    "rejected_\($0)"
                } ?? "rejected"
            case .invalidResponse:
                category = "invalid_response"
            }
        } else {
            category = "other"
        }

        logger.error(
            "TV connection/control failure: \(category, privacy: .public)"
        )
    }

    func recordPurchaseFailure(
        operation: String
    ) {
        logger.error(
            "StoreKit operation failed: \(operation, privacy: .public)"
        )
    }

    func recordVendorFailure(
        platform: String,
        category: String
    ) {
        logger.error(
            "Vendor request failed: \(platform, privacy: .public) / \(category, privacy: .public)"
        )
    }

    func didReceive(
        _ payloads: [MXMetricPayload]
    ) {
        logger.info(
            "MetricKit delivered \(payloads.count, privacy: .public) metric payload(s)"
        )
    }

    func didReceive(
        _ payloads: [MXDiagnosticPayload]
    ) {
        logger.error(
            "MetricKit delivered \(payloads.count, privacy: .public) diagnostic payload(s)"
        )
    }
}

struct AppSettings {
    enum Keys {
        static let onboardingCompleted = "orbit.onboardingCompleted"
        static let tvSetupDeferred = "orbit.tvSetupDeferred"
        static let darkMode = "orbit.darkMode"
        static let hapticsEnabled = "orbit.hapticsEnabled"
        static let keepScreenAwake = "orbit.keepScreenAwake"
        static let selectedDeviceID = "orbit.selectedDeviceID"
        static let savedDevices = "orbit.savedDevices"
        /// Local recovery copy of an unreadable native saved-TV record.
        static let savedDevicesRecovery = "orbit.savedDevicesRecovery"
        /// Written by older versions only. Finding either one means this
        /// is an update, not a fresh install.
        static let lastPairedDeviceID = "orbit.lastPairedDeviceID"
        static let pairedHistoryIDs = "orbit.pairedHistoryIDs"
        /// Epoch seconds of each saved TV's last successful connection,
        /// keyed by device ID.
        static let lastConnectedAt = "orbit.lastConnectedAt"
        static let premiumOverride = "orbit.premiumOverride"
        static let postPairingPaywallShown = "orbit.postPairingPaywallShown"
        /// Start-of-trial-end-day timestamp of the last trial banner the
        /// user dismissed, so it stays dismissed for that trial only.
        static let trialBannerDismissedFor = "orbit.trialBannerDismissedFor"
        static let installationInitialized = "orbit.installationInitialized"
        static let freeDeviceID = "orbit.freeDeviceID"
        static let remoteCustomization = "orbit.remoteCustomization"
        static let remoteFavorites = "orbit.remoteFavorites"
        /// Encoded LastReachedTVRecord for the TV that last connected
        /// successfully — probed first on the next launch's scan.
        static let lastReachedTV = "orbit.lastReachedTV"
    }
}

extension Color {
    static let orbitBackground = Color(uiColor: .systemGroupedBackground)
    /// Flat card wash — a quiet step up from the canvas instead of an
    /// opaque card, so content sits directly on the background with
    /// muted `orbitSeparator` dividers doing the grouping.
    static let orbitSurface = orbitDynamic(
        light: UIColor(white: 0, alpha: 0.07),
        dark: UIColor(white: 1, alpha: 0.11)
    )
    /// A round icon badge sitting on top of `orbitSurface`.
    static let orbitBadge = orbitDynamic(
        light: UIColor(white: 0, alpha: 0.06),
        dark: UIColor(white: 1, alpha: 0.09)
    )
    /// Secondary text that stays readable on `orbitSurface`.
    static let orbitSecondary = orbitDynamic(
        light: UIColor(red: 0.36, green: 0.36, blue: 0.38, alpha: 1),
        dark: UIColor(red: 0.68, green: 0.68, blue: 0.70, alpha: 1)
    )
    static let orbitError = orbitDynamic(
        light: UIColor(red: 0.70, green: 0.15, blue: 0.12, alpha: 1),
        dark: UIColor(red: 1.00, green: 0.54, blue: 0.50, alpha: 1)
    )
    static let orbitErrorSurface = orbitDynamic(
        light: UIColor(red: 1.00, green: 0.23, blue: 0.19, alpha: 0.14),
        dark: UIColor(red: 1.00, green: 0.27, blue: 0.23, alpha: 0.24)
    )
    static let orbitConnected = orbitDynamic(
        light: UIColor(red: 0.14, green: 0.54, blue: 0.24, alpha: 1),
        dark: UIColor(red: 0.19, green: 0.82, blue: 0.35, alpha: 1)
    )
    static let orbitSurfaceRaised = Color(uiColor: .tertiarySystemGroupedBackground)
    static let orbitSeparator = Color(uiColor: .separator).opacity(0.30)
    static let orbitPower = Color(red: 0.95, green: 0.20, blue: 0.18)

    private static func orbitDynamic(light: UIColor, dark: UIColor) -> Color {
        Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? dark : light })
    }
}

private struct OrbitRaisedPanelModifier: ViewModifier {
    let cornerRadius: CGFloat
    let shadowOpacity: Double

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(
                    cornerRadius: cornerRadius,
                    style: .continuous
                )
                .fill(Color.orbitSurface)
            )
                        .shadow(
                color: Color.black.opacity(
                    shadowOpacity
                ),
                radius: 8,
                x: 0,
                y: 3
            )
    }
}

extension View {
    func orbitRaisedPanel(
        cornerRadius: CGFloat = 18,
        shadowOpacity: Double = 0.05
    ) -> some View {
        modifier(
            OrbitRaisedPanelModifier(
                cornerRadius: cornerRadius,
                shadowOpacity: shadowOpacity
            )
        )
    }
}

// MARK: - Motion
//
// Every animation in the app comes from here. Motion only confirms a
// change: fades and a short press, no springs, slides or decoration.
// Sheets and navigation keep the iOS defaults.

enum OrbitMotion {
    /// A pressed key returning to rest. Pressing down is instant.
    static let release = Animation.easeOut(duration: 0.10)
    /// Anything appearing, disappearing or swapping in place.
    static let fade = Animation.easeOut(duration: 0.15)
    static let pressedScale: CGFloat = 0.98
}

private struct OrbitPressEffect: ViewModifier {
    let isPressed: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .scaleEffect(isPressed && !reduceMotion ? OrbitMotion.pressedScale : 1)
            .animation(isPressed ? nil : OrbitMotion.release, value: isPressed)
    }
}

extension View {
    /// The pressed look of a key: a gray wash and a slight shrink.
    func orbitPressed(_ isPressed: Bool, cornerRadius: CGFloat) -> some View {
        orbitPressed(
            isPressed,
            shape: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        )
    }

    func orbitPressed<S: Shape>(_ isPressed: Bool, shape: S) -> some View {
        overlay(
            shape
                .fill(isPressed ? Color.primary.opacity(0.08) : Color.clear)
                .allowsHitTesting(false)
        )
        .modifier(OrbitPressEffect(isPressed: isPressed))
    }
}

struct OrbitPressStyle: ButtonStyle {
    let shape: AnyShape
    var onPressChange: ((Bool) -> Void)?

    init(cornerRadius: CGFloat = 22) {
        shape = AnyShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }

    init(shape: AnyShape, onPressChange: ((Bool) -> Void)? = nil) {
        self.shape = shape
        self.onPressChange = onPressChange
    }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .orbitPressed(configuration.isPressed, shape: shape)
            .onChange(of: configuration.isPressed) { _, pressed in
                onPressChange?(pressed)
            }
    }
}

/// The one black main action on a screen. Gray while it can't be used.
struct OrbitPrimaryButtonStyle: ButtonStyle {
    var height: CGFloat = 56

    func makeBody(configuration: Configuration) -> some View {
        PrimaryButton(configuration: configuration, height: height)
    }

    private struct PrimaryButton: View {
        let configuration: Configuration
        let height: CGFloat
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .font(.headline)
                .foregroundStyle(
                    isEnabled ? Color(uiColor: .systemBackground) : .orbitSecondary
                )
                .padding(.horizontal, 20)
                .frame(maxWidth: .infinity, minHeight: height)
                .background(
                    Capsule(style: .continuous)
                        .fill(
                            isEnabled
                            ? Color.primary.opacity(configuration.isPressed ? 0.78 : 1)
                            : .orbitSurface
                        )
                )
                .contentShape(Capsule())
                .modifier(OrbitPressEffect(isPressed: configuration.isPressed))
        }
    }
}

// MARK: - Haptics
//
// Views say what happened; only this file decides how it feels.
// Controls report presses. The model reports only failed commands,
// so one touch never buzzes twice.

enum OrbitFeedback {
    /// A key was sent to the TV, or an ordinary action was taken.
    case key
    /// OK and Power.
    case confirm
    /// A held key started repeating. The repeats themselves are silent.
    case repeatStart
    /// A choice changed: mode, pin, favorite, swipe step.
    case selection
    /// Pairing or purchase completed.
    case success
    /// A command or pairing failed.
    case failure
}

@MainActor
final class Haptics {
    static let shared = Haptics()

    // Kept alive so prepare() can cut latency on the next press.
    private let light = UIImpactFeedbackGenerator(style: .light)
    private let medium = UIImpactFeedbackGenerator(style: .medium)
    private let picker = UISelectionFeedbackGenerator()
    private let outcome = UINotificationFeedbackGenerator()
    private var lastFailure = Date.distantPast

    private init() {}

    func play(_ feedback: OrbitFeedback) {
        guard UserDefaults.standard.object(forKey: AppSettings.Keys.hapticsEnabled) as? Bool ?? true else { return }

        switch feedback {
        case .key, .repeatStart:
            light.impactOccurred()
            light.prepare()
        case .confirm:
            medium.impactOccurred()
            medium.prepare()
        case .selection:
            picker.selectionChanged()
            picker.prepare()
        case .success:
            outcome.notificationOccurred(.success)
        case .failure:
            // Several queued commands can fail together: buzz once.
            guard Date().timeIntervalSince(lastFailure) > 1 else { return }
            lastFailure = Date()
            outcome.notificationOccurred(.error)
        }
    }
}

struct KeychainStore {
    enum KeychainError: Error {
        case unexpectedStatus(OSStatus)
    }

    private static var service: String {
        Bundle.main.bundleIdentifier ?? "com.dantopspin.orbitremote"
    }

    static func prepareForCurrentInstall(
        defaults: UserDefaults = .standard,
        clearCredentials: () -> Void = { KeychainStore.removeAll() }
    ) {
        guard !defaults.bool(forKey: AppSettings.Keys.installationInitialized) else { return }

        // Older native installs may have persisted pairing state before
        // this marker existed. Preserve their credentials during an update.
        // A genuinely fresh install still clears credentials left by a reinstall.
        let hasExistingState =
            defaults.bool(forKey: AppSettings.Keys.onboardingCompleted) ||
            defaults.object(forKey: AppSettings.Keys.savedDevices) != nil ||
            defaults.object(forKey: AppSettings.Keys.selectedDeviceID) != nil ||
            defaults.object(forKey: AppSettings.Keys.lastPairedDeviceID) != nil ||
            defaults.object(forKey: AppSettings.Keys.pairedHistoryIDs) != nil ||
            defaults.object(forKey: AppSettings.Keys.freeDeviceID) != nil ||
            defaults.object(forKey: AppSettings.Keys.lastReachedTV) != nil

        if !hasExistingState {
            clearCredentials()
        }

        defaults.set(true, forKey: AppSettings.Keys.installationInitialized)
    }

    static func set(_ data: Data, for key: String) throws {
        let lookup: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]

        let updates: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]

        let updateStatus = SecItemUpdate(lookup as CFDictionary, updates as CFDictionary)

        if updateStatus == errSecSuccess {
            return
        }

        guard updateStatus == errSecItemNotFound else {
            throw KeychainError.unexpectedStatus(updateStatus)
        }

        var add = lookup
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly

        let addStatus = SecItemAdd(add as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw KeychainError.unexpectedStatus(addStatus)
        }
    }

    static func data(for key: String) throws -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)

        if status == errSecItemNotFound {
            return nil
        }

        guard status == errSecSuccess else {
            throw KeychainError.unexpectedStatus(status)
        }

        return result as? Data
    }

    static func setCodable<T: Encodable>(_ value: T, for key: String) throws {
        try set(JSONEncoder().encode(value), for: key)
    }

    static func codable<T: Decodable>(_ type: T.Type, for key: String) throws -> T? {
        guard let data = try data(for: key) else { return nil }
        return try JSONDecoder().decode(type, from: data)
    }

    static func remove(_ key: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]

        SecItemDelete(query as CFDictionary)
    }

    static func removeAll() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service
        ]

        SecItemDelete(query as CFDictionary)
    }
}

struct PairingCredentialStore {
    static func key(platform: TVPlatform, deviceID: String) -> String {
        "pairing.\(platform.rawValue).\(deviceID)"
    }

    static func save<T: Encodable>(
        _ credential: T,
        platform: TVPlatform,
        deviceID: String
    ) throws {
        try KeychainStore.setCodable(
            credential,
            for: key(platform: platform, deviceID: deviceID)
        )
    }

    static func load<T: Decodable>(
        _ type: T.Type,
        platform: TVPlatform,
        deviceID: String
    ) throws -> T? {
        try KeychainStore.codable(
            type,
            for: key(platform: platform, deviceID: deviceID)
        )
    }

    static func remove(platform: TVPlatform, deviceID: String) {
        KeychainStore.remove(key(platform: platform, deviceID: deviceID))
    }
}


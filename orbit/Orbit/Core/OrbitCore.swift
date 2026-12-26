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
        /// ID of the last TV a successful connection reached, so Orbit
        /// can offer one-tap reconnection to that TV on the next launch.
        static let lastPairedDeviceID = "orbit.lastPairedDeviceID"
        /// IDs of the last paired TVs, most recent first (max 3), so
        /// the pairing menu can offer one-tap reconnection to any of
        /// them.
        static let pairedHistoryIDs = "orbit.pairedHistoryIDs"
        /// Set after the user forgets the TV the session belonged to:
        /// the next launch shows the empty pairing state instead of
        /// auto-reconnecting to the forgotten TV.
        static let autoConnectSuppressed = "orbit.autoConnectSuppressed"
        /// Epoch seconds of each TV's last successful connection,
        /// keyed by device ID, so the pairing menu can show a relative
        /// "last connected" time under each recent TV.
        static let lastConnectedAt = "orbit.lastConnectedAt"
        /// Device IDs pinned in the Recent TVs menu — they always lead
        /// the section, in history order.
        static let pinnedRecentDeviceIDs = "orbit.pinnedRecentDeviceIDs"
        /// How the Recent TVs section is ordered — pairing history or
        /// alphabetically — persisted across launches.
        static let recentSortOrder = "orbit.recentSortOrder"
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

// Semantic design tokens shared by every Orbit screen. System colors
// resolve automatically for light, dark and increased-contrast appearances.
enum OrbitDesign {
    static let controlRadius: CGFloat = 22
    static let panelRadius: CGFloat = 18
    static let primaryButtonHeight: CGFloat = 54
    static let minimumTouchTarget: CGFloat = 44
    static let pressScale: CGFloat = 0.985
    static let pressDuration: Double = 0.10
    static let pressOverlayOpacity: Double = 0.08
    static let disabledOpacity: Double = 0.55

    enum Elevation: Equatable {
        case control, panel, raisedPanel, subtlePanel, floating, hero, power, selected, unselected

        var metrics: (opacity: Double, radius: CGFloat, y: CGFloat) {
            switch self {
            case .control: return (0.05, 6, 3)
            case .panel: return (0.06, 10, 4)
            case .raisedPanel: return (0.05, 8, 3)
            case .subtlePanel: return (0.035, 8, 3)
            case .floating: return (0.08, 12, 4)
            case .hero: return (0.08, 14, 6)
            case .power: return (0.22, 10, 4)
            case .selected: return (0.055, 8, 3)
            case .unselected: return (0.035, 5, 3)
            }
        }
    }
}

extension Color {
    static let orbitAccent = Color.primary
    static let orbitOnAccent = Color(uiColor: .systemBackground)
    static let orbitSuccess = Color(uiColor: .systemGreen)
    static let orbitWarning = Color(uiColor: .systemOrange)
    static let orbitSubtleSurface = Color.primary.opacity(0.045)
    static let orbitBackground = Color(uiColor: .systemGroupedBackground)
    /// Flat card wash — a quiet step up from the canvas instead of an
    /// opaque card, so content sits directly on the background with
    /// muted `orbitSeparator` dividers doing the grouping.
    static let orbitSurface = Color.primary.opacity(0.07)
    static let orbitSurfaceRaised = Color(uiColor: .tertiarySystemGroupedBackground)
    static let orbitSeparator = Color(uiColor: .separator).opacity(0.30)
    static let orbitPower = Color(red: 0.95, green: 0.20, blue: 0.18)
    static let orbitOnPower = Color.white
}

private struct OrbitRaisedPanelModifier: ViewModifier {
    let cornerRadius: CGFloat
    let elevation: OrbitDesign.Elevation

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(
                    cornerRadius: cornerRadius,
                    style: .continuous
                )
                .fill(Color.orbitSurface)
            )
            .orbitShadow(elevation)
    }
}

extension View {
    func orbitShadow(_ elevation: OrbitDesign.Elevation) -> some View {
        let metrics = elevation.metrics
        return shadow(
            color: (elevation == .power ? Color.orbitPower : Color.black)
                .opacity(metrics.opacity),
            radius: metrics.radius, x: 0, y: metrics.y
        )
    }

    func orbitRaisedPanel(
        cornerRadius: CGFloat = OrbitDesign.panelRadius,
        elevation: OrbitDesign.Elevation = .raisedPanel
    ) -> some View {
        modifier(
            OrbitRaisedPanelModifier(
                cornerRadius: cornerRadius,
                elevation: elevation
            )
        )
    }
}

struct OrbitPressStyle: ButtonStyle {
    var cornerRadius: CGFloat = OrbitDesign.controlRadius
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled

    init(cornerRadius: CGFloat = OrbitDesign.controlRadius) {
        self.cornerRadius = cornerRadius
    }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(
                configuration.isPressed && !reduceMotion && isEnabled
                ? OrbitDesign.pressScale
                : 1
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(
                        configuration.isPressed && isEnabled
                        ? Color.orbitAccent.opacity(OrbitDesign.pressOverlayOpacity)
                        : Color.clear
                    )
                    .allowsHitTesting(false)
            )
            .opacity(isEnabled ? 1 : OrbitDesign.disabledOpacity)
            .animation(
                reduceMotion || configuration.isPressed ? nil : .easeOut(duration: OrbitDesign.pressDuration),
                value: configuration.isPressed
            )
    }
}

struct OrbitPrimaryButtonStyle: ButtonStyle {
    var height: CGFloat = OrbitDesign.primaryButtonHeight
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled

    init(height: CGFloat = OrbitDesign.primaryButtonHeight) {
        self.height = height
    }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(Color.orbitOnAccent)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .background(
                Capsule(style: .continuous)
                    .fill(Color.orbitAccent.opacity(configuration.isPressed && isEnabled ? 0.78 : 1))
            )
            .scaleEffect(
                configuration.isPressed && !reduceMotion && isEnabled
                ? OrbitDesign.pressScale : 1
            )
            .opacity(isEnabled ? 1 : OrbitDesign.disabledOpacity)
            .animation(
                reduceMotion || configuration.isPressed ? nil : .easeOut(duration: OrbitDesign.pressDuration),
                value: configuration.isPressed
            )
    }
}

@MainActor
final class Haptics {
    static let shared = Haptics()
    private init() {}
    private lazy var impactGenerator = UIImpactFeedbackGenerator(style: .light)
    private lazy var selectionGenerator = UISelectionFeedbackGenerator()

    func tap() {
        guard UserDefaults.standard.object(forKey: AppSettings.Keys.hapticsEnabled) as? Bool ?? true else { return }
        impactGenerator.impactOccurred(intensity: 0.65)
        impactGenerator.prepare()
    }

    func selection() {
        guard UserDefaults.standard.object(forKey: AppSettings.Keys.hapticsEnabled) as? Bool ?? true else { return }
        selectionGenerator.selectionChanged()
        selectionGenerator.prepare()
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


import Foundation
import SwiftUI
import StoreKit
import UIKit
import Observation
import Network

@MainActor
@Observable
final class DeviceStore {
    private(set) var devices: [TVDevice] = []
    var selectedDeviceID: String?
    @ObservationIgnored private var savedRecoverySnapshot: [String: Any]?

    var hasUnreadableSavedDevices: Bool { savedRecoverySnapshot != nil }

    init() { load() }

    var selectedDevice: TVDevice? {
        devices.first { $0.id == selectedDeviceID }
    }

    var availableDevices: [TVDevice] {
        devices.filter {
            TVPlatformAvailability.isEnabled(
                $0.platform
            )
        }
    }

    func ensureAvailableSelection() {
        // On startup a decode failure is not equivalent to an empty store.
        // Never rewrite the user's original bytes just to normalize selection.
        guard !hasUnreadableSavedDevices else { return }
        if let selectedDevice,
           TVPlatformAvailability.isEnabled(
               selectedDevice.platform
           ) {
            return
        }

        selectedDeviceID =
            availableDevices.first?.id
        persist()
    }

    @discardableResult
    func addOrUpdate(_ device: TVDevice) -> TVDevice {
        if let index = matchingIndex(for: device) {
            let previous = devices[index]
            let merged = merge(
                previous,
                with: device
            )
            devices[index] = merged
            selectedDeviceID = merged.id
            persist()
            return merged
        }

        devices.append(device)
        selectedDeviceID = device.id
        persist()
        return device
    }

    func select(_ device: TVDevice) {
        selectedDeviceID = device.id
        persist()
    }

    func updateCapabilities(for deviceID: String, capabilities: Set<TVCapability>) {
        guard let index = devices.firstIndex(where: { $0.id == deviceID }) else { return }
        guard devices[index].capabilities != capabilities else { return }

        devices[index].capabilities = capabilities
        persist()
    }

    func rename(_ device: TVDevice, to name: String) {
        guard let index = devices.firstIndex(where: { $0.id == device.id }) else { return }
        devices[index].name = name
        persist()
    }

    func setRoomName(
        for deviceID: String,
        to roomName: String?
    ) {
        guard let index = devices.firstIndex(
            where: { $0.id == deviceID }
        ) else {
            return
        }

        let trimmed = roomName?
            .trimmingCharacters(
                in: .whitespacesAndNewlines
            )

        devices[index].roomName =
            (trimmed?.isEmpty == false)
            ? trimmed
            : nil
        persist()
    }

    func matchesStoredDevice(
        _ incoming: TVDevice,
        id storedID: String
    ) -> Bool {
        guard let saved = devices.first(
            where: { $0.id == storedID }
        ),
        saved.platform == incoming.platform else {
            return false
        }

        if saved.id == incoming.id {
            return true
        }

        let savedAliases =
            Self.trustedIdentitySet(
                for: saved
            )
        let incomingAliases =
            Self.trustedIdentitySet(
                for: incoming
            )

        return !savedAliases.isEmpty &&
            !incomingAliases.isEmpty &&
            !savedAliases.isDisjoint(
                with: incomingAliases
            )
    }

    func reconcile(oldDeviceID: String, with resolvedDevice: TVDevice) {
        guard let oldIndex = devices.firstIndex(
            where: { $0.id == oldDeviceID }
        ) else {
            addOrUpdate(resolvedDevice)
            return
        }

        let previous = devices[oldIndex]

        // If this resolution points at a TV we already know, merge into
        // that canonical record. Never replace a saved Pro record with a
        // transient discovery/manual candidate, because that would lose
        // the user's custom name and room label.
        if oldDeviceID != resolvedDevice.id,
           let canonicalIndex = devices.firstIndex(
               where: { $0.id == resolvedDevice.id }
           ) {
            var merged = merge(
                devices[canonicalIndex],
                with: resolvedDevice
            )

            merged.formDiscoveryAliases(
                previous.discoveryAliases.filter {
                    Self.isTrustedIdentity(
                        $0,
                        platform: previous.platform
                    )
                }
            )

            if Self.isTrustedIdentity(
                oldDeviceID,
                platform: previous.platform
            ) {
                merged.formDiscoveryAliases(
                    [oldDeviceID]
                )
            }

            devices[canonicalIndex] = merged
            devices.removeAll {
                $0.id == oldDeviceID &&
                $0.id != merged.id
            }

            if selectedDeviceID == oldDeviceID {
                selectedDeviceID = merged.id
            }

            if UserDefaults.standard.string(
                forKey: AppSettings.Keys.freeDeviceID
            ) == oldDeviceID {
                UserDefaults.standard.set(
                    merged.id,
                    forKey: AppSettings.Keys.freeDeviceID
                )
            }

            persist()
            return
        }

        let genericNames: Set<String> = [
            "Roku",
            "Roku TV",
            "Samsung TV",
            "LG TV",
            "Android TV",
            "Fire TV",
            "Smart TV",
            previous.platform.displayName
        ]

        var merged = resolvedDevice
        if previous.id == resolvedDevice.id, previous.platform == resolvedDevice.platform {
            merged.macAddresses = TVMACAddress.normalized((previous.macAddresses ?? []) + (resolvedDevice.macAddresses ?? []))
            merged.manualWakeMAC = previous.manualWakeMAC
        }
        merged.roomName = previous.roomName
        merged.formDiscoveryAliases(
            previous.discoveryAliases.filter {
                Self.isTrustedIdentity(
                    $0,
                    platform: previous.platform
                )
            }
        )

        if oldDeviceID != resolvedDevice.id,
           Self.isTrustedIdentity(
               oldDeviceID,
               platform: previous.platform
           ) {
            merged.formDiscoveryAliases(
                [oldDeviceID]
            )
        }

        if !genericNames.contains(previous.name) {
            merged.name = previous.name
        }

        devices[oldIndex] = merged

        if selectedDeviceID == oldDeviceID {
            selectedDeviceID = merged.id
        }

        if UserDefaults.standard.string(
            forKey: AppSettings.Keys.freeDeviceID
        ) == oldDeviceID {
            UserDefaults.standard.set(
                merged.id,
                forKey: AppSettings.Keys.freeDeviceID
            )
        }

        persist()
    }

    @discardableResult
    func refreshKnownDevices(
        from discoveredDevices: [TVDevice],
        protectedIDs: Set<String> = []
    ) -> Set<String> {
        var endpointChanges: Set<String> = []
        var didChange = false

        for discovered in discoveredDevices {
            guard let index = matchingIndex(
                for: discovered
            ) else {
                continue
            }

            let previous = devices[index]
            guard !protectedIDs.contains(previous.id) else { continue }
            let merged = merge(
                previous,
                with: discovered
            )

            if previous.host != merged.host ||
                effectivePort(
                    for: previous
                ) != effectivePort(
                    for: merged
                ) {
                endpointChanges.insert(previous.id)
            }

            if previous != merged {
                devices[index] = merged
                didChange = true
            }
        }

        if didChange {
            persist()
        }

        return endpointChanges
    }

    /// Only a freshly protocol-identified candidate can enter this path.
    /// Do not merge names, aliases, capabilities, Free slot or selection.
    @discardableResult
    func updateVerifiedEndpoint(savedID: String, candidate: TVDevice) -> Bool {
        guard let index = devices.firstIndex(where: { $0.id == savedID }),
              TVReconnectIdentity.matches(expectedID: savedID, platform: devices[index].platform, candidate: candidate),
              devices[index].host != candidate.host || devices[index].port != candidate.port else { return false }
        devices[index].host = candidate.host
        devices[index].port = candidate.port
        persist()
        return true
    }

    func updateVerifiedMACAddresses(deviceID: String, platform: TVPlatform, addresses: [String]) {
        guard let index = devices.firstIndex(where: { $0.id == deviceID && $0.platform == platform }),
              TVReconnectIdentity.expectedID(for: devices[index]) == deviceID,
              let addresses = TVMACAddress.normalized(addresses) else { return }
        let merged = TVMACAddress.normalized((devices[index].macAddresses ?? []) + addresses)
        guard merged != devices[index].macAddresses else { return }
        devices[index].macAddresses = merged
        persist()
    }

    @discardableResult
    func setManualWakeAddress(deviceID: String, value: String) -> Bool {
        guard let index = devices.firstIndex(where: { $0.id == deviceID }),
              TVReconnectIdentity.expectedID(for: devices[index]) == deviceID else { return false }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = TVMACAddress.normalized([trimmed])?.first
        guard trimmed.isEmpty || normalized != nil else { return false }
        devices[index].manualWakeMAC = normalized
        persist()
        return true
    }

    private func matchingIndex(
        for incoming: TVDevice
    ) -> Int? {
        if let exact = devices.firstIndex(
            where: { $0.id == incoming.id }
        ) {
            return exact
        }

        let incomingAliases =
            Self.trustedIdentitySet(
                for: incoming
            )

        guard !incomingAliases.isEmpty else {
            return nil
        }

        return devices.firstIndex { saved in
            guard saved.platform ==
                    incoming.platform else {
                return false
            }

            let savedAliases =
                Self.trustedIdentitySet(
                    for: saved
                )

            return !savedAliases.isEmpty &&
                !savedAliases.isDisjoint(
                    with: incomingAliases
                )
        }
    }

    private func merge(
        _ previous: TVDevice,
        with incoming: TVDevice
    ) -> TVDevice {
        var merged = previous
        if previous.id == incoming.id, previous.platform == incoming.platform {
            merged.macAddresses = TVMACAddress.normalized((previous.macAddresses ?? []) + (incoming.macAddresses ?? []))
        }
        merged.host = incoming.host
        merged.port = incoming.port ?? previous.port

        merged.discoveryIDs =
            previous.discoveryAliases
                .union(
                    incoming.discoveryAliases
                )
                .filter {
                    Self.isTrustedIdentity(
                        $0,
                        platform: previous.platform
                    )
                }

        if previous.id != incoming.id,
           Self.isTrustedIdentity(
               incoming.id,
               platform: incoming.platform
           ) {
            merged.formDiscoveryAliases(
                [incoming.id]
            )
        }

        let genericNames: Set<String> = [
            "Smart TV",
            "Roku",
            "Roku TV",
            "Samsung TV",
            "LG TV",
            "Android TV",
            "Fire TV",
            previous.platform.displayName
        ]

        if genericNames.contains(previous.name),
           !incoming.name.isEmpty {
            merged.name = incoming.name
        }

        if merged.capabilities.isEmpty,
           !incoming.capabilities.isEmpty {
            merged.capabilities = incoming.capabilities
        }

        return merged
    }

    private func effectivePort(
        for device: TVDevice
    ) -> Int? {
        device.port ??
            Self.defaultPort(
                for: device.platform
            )
    }

    private static func defaultPort(
        for platform: TVPlatform
    ) -> Int? {
        switch platform {
        case .roku:
            return 8060
        case .samsung:
            return 8002
        case .lgWebOS:
            return 3001
        case .androidTV:
            return 6466
        case .fireTV:
            return 8080
        case .vizio:
            return 7345
        case .philips:
            return 1925
        case .vestel:
            return 56_790
        case .panasonic:
            return PanasonicTV.port
        default:
            return nil
        }
    }

    private static func trustedIdentitySet(
        for device: TVDevice
    ) -> Set<String> {
        device.discoveryAliases
            .union([device.id])
            .filter {
                isTrustedIdentity(
                    $0,
                    platform: device.platform
                )
            }
    }

    private static func isTrustedIdentity(
        _ id: String,
        platform: TVPlatform
    ) -> Bool {
        let lowered = id.lowercased()

        if platform == .vizio || platform == .philips {
            let prefix = platform == .vizio ? "vizio-" : "philips-"
            return lowered.hasPrefix(prefix) && lowered.dropFirst(prefix.count).count == 64 && lowered.dropFirst(prefix.count).utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
        }

        if platform == .vestel {
            return lowered.hasPrefix("vestel-") && TVMACAddress.bytes(String(lowered.dropFirst("vestel-".count))) != nil
        }

        if platform == .androidTV {
            guard lowered.hasPrefix("androidtv-") else {
                return false
            }

            let suffix = lowered.dropFirst(
                "androidtv-".count
            )

            return suffix.count == 32 &&
                suffix.allSatisfy {
                    $0.isNumber ||
                    ("a"..."f").contains(
                        String($0)
                    )
                }
        }

        let prefixes: [TVPlatform: String] = [
            .roku: "roku-",
            .samsung: "samsung-",
            .lgWebOS: "lg-",
            .fireTV: "firetv-",
            .panasonic: "panasonic-"
        ]

        guard let prefix = prefixes[platform],
              lowered.hasPrefix(prefix) else {
            return true
        }

        let suffix = String(
            lowered.dropFirst(prefix.count)
        )
        let octets = suffix
            .split(separator: ".")
            .compactMap { Int($0) }

        let isIPv4 =
            octets.count == 4 &&
            octets.allSatisfy {
                (0...255).contains($0)
            }

        return !isIPv4
    }

    func discardTransientDevice(
        id: String
    ) {
        devices.removeAll { $0.id == id }

        if selectedDeviceID == id {
            selectedDeviceID = nil
        }

        persist()
    }

    private static func isProvisionalIdentity(
        _ id: String,
        platform: TVPlatform,
        host: String
    ) -> Bool {
        let prefix: String

        switch platform {
        case .roku:
            prefix = "roku"
        case .samsung:
            prefix = "samsung"
        case .lgWebOS:
            prefix = "lg"
        case .androidTV:
            prefix = "androidtv"
        case .fireTV:
            prefix = "firetv"
        case .vizio:
            prefix = "vizio"
        case .philips:
            prefix = "philips"
        case .vestel:
            prefix = "vestel"
        case .panasonic:
            prefix = "panasonic"
        default:
            return false
        }

        return id.lowercased() ==
            "\(prefix)-\(host.lowercased())"
    }

    func remove(_ device: TVDevice, selecting nextID: String? = nil) {
        let wasFreeDevice =
            UserDefaults.standard.string(
                forKey: AppSettings.Keys.freeDeviceID
            ) == device.id

        devices.removeAll {
            $0.id == device.id
        }

        if selectedDeviceID == device.id {
            selectedDeviceID = nextID ?? devices.first?.id
        }

        if wasFreeDevice {
            if let selectedDeviceID {
                UserDefaults.standard.set(
                    selectedDeviceID,
                    forKey: AppSettings.Keys.freeDeviceID
                )
            } else {
                UserDefaults.standard.removeObject(
                    forKey: AppSettings.Keys.freeDeviceID
                )
            }
        }

        PairingCredentialStore.remove(
            platform: device.platform,
            deviceID: device.id
        )
        TVKeyPin.remove(platform: device.platform, deviceID: device.id)
        persist()
    }

    private func load() {
        selectedDeviceID = UserDefaults.standard.string(forKey: AppSettings.Keys.selectedDeviceID)
        guard let stored = UserDefaults.standard.object(forKey: AppSettings.Keys.savedDevices) else { return }
        guard let data = stored as? Data,
              let decoded = try? JSONDecoder().decode([TVDevice].self, from: data) else {
            var recovery: [String: Any] = ["savedDevices": stored]
            recovery["selectedDeviceID"] = selectedDeviceID
            recovery["freeDeviceID"] = UserDefaults.standard.string(forKey: AppSettings.Keys.freeDeviceID)
            savedRecoverySnapshot = recovery
            return
        }

        devices = decoded

        if selectedDevice == nil {
            selectedDeviceID = devices.first?.id
        }
    }

    private func persist() {
        guard let data = try? SavedTVPersistence.encode(devices) else { return }
        let defaults = UserDefaults.standard
        if let recoverySnapshot = savedRecoverySnapshot,
           let unreadable = recoverySnapshot["savedDevices"] {
            // Preserve the original record and related selection metadata
            // before an explicit mutation writes a new valid native record.
            // Never overwrite an earlier, different recovery record.
            let recoveryKey = AppSettings.Keys.savedDevicesRecovery
            if let existing = defaults.object(forKey: recoveryKey) {
                guard let recovery = existing as? [String: Any],
                      let previous = recovery["savedDevices"] as? NSObject,
                      previous.isEqual(unreadable) else {
                    OrbitDiagnostics.shared.recordVendorFailure(platform: "local_store", category: "recovery_conflict")
                    return
                }
            } else {
                defaults.set(recoverySnapshot, forKey: recoveryKey)
                // A failed backup must never allow destructive replacement.
                guard let saved = defaults.dictionary(forKey: recoveryKey),
                      let original = saved["savedDevices"] as? NSObject,
                      original.isEqual(unreadable) else { return }
            }
            savedRecoverySnapshot = nil
        }
        defaults.set(data, forKey: AppSettings.Keys.savedDevices)
        defaults.set(selectedDeviceID, forKey: AppSettings.Keys.selectedDeviceID)
    }
}

@MainActor
final class TVAdapterEventEmitter {
    private var generation = 0
    private var continuation:
        AsyncStream<TVAdapterEvent>.Continuation?

    var stream: AsyncStream<TVAdapterEvent> {
        generation += 1
        let currentGeneration = generation

        continuation?.finish()

        let pair = AsyncStream<TVAdapterEvent>.makeStream(
            bufferingPolicy: .bufferingNewest(32)
        )
        continuation = pair.continuation

        pair.continuation.onTermination = {
            [weak self] _ in

            Task { @MainActor in
                guard let self,
                      self.generation == currentGeneration else {
                    return
                }

                self.continuation = nil
            }
        }

        return pair.stream
    }

    func yield(_ event: TVAdapterEvent) {
        continuation?.yield(event)
    }

    func finish() {
        generation += 1
        continuation?.finish()
        continuation = nil
    }
}

@MainActor
protocol TVControlling: AnyObject {
    var device: TVDevice { get }
    var events: AsyncStream<TVAdapterEvent> { get }
    /// What the TV has reported by itself so far. Empty when it reports nothing.
    var liveState: TVLiveState { get }
    /// What a finished `send` proves.
    var delivery: TVDelivery { get }
    /// False once a permanent connection is known to be gone.
    var isOpen: Bool { get }
    /// Told each step of connecting that the TV has proven.
    var onStage: ((TVConnectionStage) -> Void)? { get set }
    /// Asks a TV that reports nothing by itself. Nil when it can't be asked or
    /// didn't answer, which says nothing about whether it is on.
    func readState() async -> TVLiveState?

    func connect() async throws -> TVConnectionInfo
    func disconnect() async

    func pairingRequirement() async throws -> TVPairingRequirement
    func pair(using response: TVPairingResponse) async throws

    func send(_ command: RemoteCommand) async throws
    func beginPress(_ command: RemoteCommand) async throws
    func endPress(_ command: RemoteCommand) async throws
    func send(text: String) async throws

    func apps() async throws -> [TVApp]
    func inputs() async throws -> [TVInput]
    func launch(app: TVApp) async throws
    /// Waits for the TV to refuse the app just launched. Runs outside the
    /// button queue, so other buttons keep working meanwhile.
    func confirmLaunch() async throws
    func select(input: TVInput) async throws
}

extension TVControlling {
    var liveState: TVLiveState { TVLiveState() }
    var delivery: TVDelivery { .transmitted }
    var isOpen: Bool { true }
    var onStage: ((TVConnectionStage) -> Void)? { get { nil } set {} }
    func readState() async -> TVLiveState? { nil }

    var events: AsyncStream<TVAdapterEvent> {
        AsyncStream { continuation in
            continuation.finish()
        }
    }

    func disconnect() async {}

    func pairingRequirement() async throws -> TVPairingRequirement {
        .none
    }

    func pair(using response: TVPairingResponse) async throws {
        guard case .none = try await pairingRequirement() else {
            throw TVControlError.unsupported
        }
    }

    func beginPress(_ command: RemoteCommand) async throws {
        try await send(command)
    }

    func endPress(_ command: RemoteCommand) async throws {}

    func confirmLaunch() async throws {}
}

enum TVControlError: LocalizedError {
    case unsupported
    case unreachable
    case transport(String)
    /// The device at the TV's address isn't that TV.
    case otherDevice
    case permissionDenied(String)
    case rejected(status: Int?, message: String?)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .unsupported:
            return "This control is not supported by the connected TV."
        case .unreachable:
            return "The TV could not be reached on your local network."
        case .transport(let message):
            return message
        case .otherDevice:
            return TVConnectionProblem.otherDeviceMessage
        case .permissionDenied(let message):
            return message
        case .rejected(_, let message):
            return message ?? "The TV rejected that command."
        case .invalidResponse:
            return "The TV returned an unexpected response."
        }
    }

    var affectsConnectionState: Bool {
        switch self {
        case .unreachable, .transport, .otherDevice:
            return true
        case .unsupported, .permissionDenied, .rejected, .invalidResponse:
            return false
        }
    }
}

enum TVPlatformAvailability {
    static func isEnabled(_ platform: TVPlatform) -> Bool {
        switch platform {
        case .roku, .fireTV:
            #if DEBUG
            return true
            #else
            return false
            #endif

        case .samsung, .lgWebOS, .androidTV: return true
        // Not tried on enough real TVs yet; Orbit says so before connecting.
        case .vizio, .philips, .vestel, .panasonic: return true
        default: return false
        }
    }
}

@MainActor
enum TVAdapterFactory {
    static func makeAdapter(for device: TVDevice, expectedIdentity: String? = nil) -> TVControlling {
        guard TVPlatformAvailability.isEnabled(device.platform) else {
            return UnsupportedTVAdapter(device: device)
        }

        switch device.platform {
        case .roku:
            #if DEBUG
            return RokuAdapter(device: device)
            #else
            return UnsupportedTVAdapter(device: device)
            #endif
        case .samsung:
            return SamsungTizenAdapter(device: device, expectedIdentity: expectedIdentity)
        case .lgWebOS:
            return LGWebOSAdapter(device: device, expectedIdentity: expectedIdentity)
        case .androidTV:
            return AndroidTVAdapter(device: device, expectedIdentity: expectedIdentity)
        case .vestel:
            return VestelTVAdapter(device: device, expectedIdentity: expectedIdentity)
        case .panasonic:
            return PanasonicVieraAdapter(device: device, expectedIdentity: expectedIdentity)
        case .philips:
            return PhilipsJointSpaceV1Adapter(device: device, expectedIdentity: expectedIdentity)
        case .vizio:
            return VizioSmartCastAdapter(device: device, expectedIdentity: expectedIdentity)
        case .fireTV:
            #if DEBUG
            return FireTVAdapter(device: device)
            #else
            return UnsupportedTVAdapter(device: device)
            #endif
        default:
            return UnsupportedTVAdapter(device: device)
        }
    }
}

final class UnsupportedTVAdapter: TVControlling {
    let device: TVDevice

    init(device: TVDevice) { self.device = device }

    func connect() async throws -> TVConnectionInfo { throw TVControlError.unsupported }
    func send(_ command: RemoteCommand) async throws { throw TVControlError.unsupported }
    func send(text: String) async throws { throw TVControlError.unsupported }
    func apps() async throws -> [TVApp] { [] }
    func inputs() async throws -> [TVInput] { [] }
    func launch(app: TVApp) async throws { throw TVControlError.unsupported }
    func select(input: TVInput) async throws { throw TVControlError.unsupported }
}

/// Persistence for the last successfully reached TV. An IP address is
/// not a secret, so it lives in UserDefaults on this device only.
enum LastReachedTVStore {
    static func save(_ device: TVDevice) {
        let record = LastReachedTVRecord(
            platformRawValue: device.platform.rawValue,
            host: device.host,
            name: device.name,
            port: device.port,
            lastConnectedAt: Date()
        )
        guard let data = try? JSONEncoder().encode(record) else { return }
        UserDefaults.standard.set(
            data,
            forKey: AppSettings.Keys.lastReachedTV
        )
    }

    static func load() -> LastReachedTVRecord? {
        guard let data = UserDefaults.standard.data(
            forKey: AppSettings.Keys.lastReachedTV
        ) else { return nil }
        return try? JSONDecoder().decode(
            LastReachedTVRecord.self,
            from: data
        )
    }

    /// Clears the record: the next launch skips the saved-TV probe and
    /// no row carries the pin badge.
    static func clear() {
        UserDefaults.standard.removeObject(
            forKey: AppSettings.Keys.lastReachedTV
        )
    }

    /// The device a saved record stands for, built without probing the
    /// network — the one-tap Reconnect path.
    static func makeDevice(
        from record: LastReachedTVRecord
    ) -> TVDevice? {
        guard let platform = TVPlatform(
            rawValue: record.platformRawValue
        ),
        TVPlatformAvailability.isEnabled(platform) else {
            return nil
        }

        return TVDevice(
            id: "saved-\(platform.rawValue)-\(record.host.lowercased())",
            name: record.name,
            platform: platform,
            host: record.host,
            port: record.port,
            capabilities: capabilities(for: platform)
        )
    }

    /// Quick reachability check for the Reconnect path: does any of
    /// the platform's own remote ports answer? One answer is enough.
    static func isReachable(
        _ record: LastReachedTVRecord
    ) async -> Bool {
        guard let platform = TVPlatform(
            rawValue: record.platformRawValue
        ) else { return false }

        return await isReachable(
            platform: platform,
            host: record.host,
            fallbackPort: record.port
        )
    }

    /// Only opens a connection; it never sends the TV a command.
    static func isReachable(
        platform: TVPlatform,
        host: String,
        fallbackPort: Int?
    ) async -> Bool {
        var ports = remotePorts(for: platform)
        if ports.isEmpty, let fallbackPort, let port = UInt16(exactly: fallbackPort) {
            ports = [port]
        }

        return await LocalTCPProbe.anyReachable(
            host: host,
            ports: ports,
            timeout: 1.2
        )
    }

    /// The remote-control ports that identify the platform, most
    /// decisive first — one answer is enough to list the TV.
    static func remotePorts(
        for platform: TVPlatform
    ) -> [UInt16] {
        switch platform {
        case .samsung:
            return [8002, 8001]
        case .lgWebOS:
            return [3001, 3000]
        case .androidTV:
            return [6466, 6467]
        case .vizio:
            return [7345, 9000]
        default:
            return []
        }
    }

    /// "2 hours ago"-style text for the row caption.
    static func relativeCaption(for date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        // Orbit's own language, not the phone's region.
        formatter.locale = Locale(
            identifier: Bundle.main.preferredLocalizations.first ?? "en"
        )
        formatter.unitsStyle = .full
        formatter.dateTimeStyle = .named
        return formatter.localizedString(
            for: date,
            relativeTo: Date()
        )
    }

    private static func capabilities(
        for platform: TVPlatform
    ) -> Set<TVCapability> {
        switch platform {
        case .samsung:
            return [
                .directionalNavigation, .touchpad, .keyboard, .power,
                .volume, .mute, .inputSelection, .appLaunching,
                .playback, .channels
            ]
        case .lgWebOS:
            return [
                .directionalNavigation, .touchpad, .keyboard, .power,
                .volume, .mute, .inputSelection, .appLaunching,
                .playback, .channels
            ]
        case .androidTV:
            return [
                .directionalNavigation, .touchpad, .keyboard, .power, .volume,
                .mute, .inputSelection, .appLaunching, .playback, .channels
            ]
        default:
            return []
        }
    }
}

/// Probes the saved TV's own remote ports before the network-wide scan
/// reports, so the TV the user actually used appears without waiting
/// for SSDP/mDNS. Protocol-based: the port that answers says what the
/// device is; nothing is guessed from names.
private enum LastReachedTVProbe {
    static func run(record: LastReachedTVRecord?) async -> TVDevice? {
        guard let record, let device = LastReachedTVStore.makeDevice(from: record) else { return nil }
        // SmartCast previews come from verified Bonjour/manual discovery, not a port-only saved hint.
        guard ![.vizio, .philips, .vestel, .panasonic].contains(device.platform), await LastReachedTVStore.isReachable(record) else { return nil }
        return device
    }

}

/// The TVs one scan has found so far, one row per TV.
/// Rows never move once shown, so a late result can't slide a different TV
/// under the user's finger.
struct DiscoveredTVList {
    /// How sure Orbit is about a row. A surer result replaces a weaker one.
    private enum Evidence: Int {
        case savedAddress
        case broadcast
        case service
    }

    private(set) var devices: [TVDevice] = []
    private var evidence: [String: Evidence] = [:]
    private var broadcasts: [String: [(device: TVDevice, response: SSDPResponse)]] = [:]

    mutating func addSaved(_ device: TVDevice) { place(device, .savedAddress) }

    /// A TV found through its own Bonjour service.
    mutating func addService(_ device: TVDevice) { place(device, .service) }

    /// One TV sends several broadcast replies. The best one names it and the
    /// others stay as aliases.
    mutating func addBroadcast(_ device: TVDevice, response: SSDPResponse) {
        let key = Self.key(device)
        broadcasts[key, default: []].append((device, response))
        let replies = broadcasts[key] ?? []

        guard var chosen = replies.min(by: { first, second in
            let ranks = (Self.rank(first.response, first.device.platform),
                         Self.rank(second.response, second.device.platform))
            return ranks.0 == ranks.1 ? first.device.id < second.device.id : ranks.0 < ranks.1
        })?.device else { return }

        chosen.formDiscoveryAliases(Set(replies.map(\.device.id)).subtracting([chosen.id]))
        place(chosen, .broadcast)
    }

    mutating func removeSaved() {
        devices.removeAll { $0.id.hasPrefix("saved-") }
    }

    private mutating func place(_ device: TVDevice, _ strength: Evidence) {
        let key = Self.key(device)

        // The same TV can answer on two addresses (Wi-Fi and cable).
        if let twin = devices.firstIndex(where: { $0.id == device.id && Self.key($0) != key }) {
            let twinKey = Self.key(devices[twin])
            guard strength.rawValue > (evidence[twinKey]?.rawValue ?? -1) else { return }
            devices.remove(at: twin)
            evidence[twinKey] = nil
        }

        guard let index = devices.firstIndex(where: { Self.key($0) == key }) else {
            devices.append(device)
            evidence[key] = strength
            return
        }

        guard strength.rawValue >= (evidence[key]?.rawValue ?? -1) else { return }
        // An address match is not an identity match, so the weaker row's
        // ID is dropped and never becomes an alias.
        devices[index] = device
        evidence[key] = strength
    }

    private static func key(_ device: TVDevice) -> String {
        "\(device.platform.rawValue)|\(device.host.lowercased())"
    }

    private static func rank(_ response: SSDPResponse, _ platform: TVPlatform) -> Int {
        let target = response.searchTarget?.lowercased() ?? ""

        switch platform {
        case .samsung: return target.contains("remotecontrolreceiver") ? 0 : 10
        case .lgWebOS: return target.contains("webos-second-screen") ? 0 : 10
        case .roku: return target == "roku:ecp" ? 0 : 10
        default: return 10
        }
    }
}

/// Everything discovery asks the network. Tests swap in their own answers.
struct DiscoverySources: Sendable {
    /// Reports each reply; returns whether the search could be sent.
    var broadcasts: @Sendable (@escaping @Sendable (SSDPResponse) -> Void) async -> Bool = {
        await SSDPScanner.scan(timeout: 5, onResponse: $0)
    }
    var services: [@Sendable () -> AsyncStream<TVDevice>] = [
        { AndroidTVBonjourScanner.stream(timeout: 5) },
        { TVBonjourScanner.stream(timeout: 5) },
        {
            TVDiscoveryStream.make { report in
                for device in await VizioBonjourScanner.scan(timeout: 5) { report(device) }
            }
        }
    ]
    var savedTV: @Sendable (LastReachedTVRecord?) async -> TVDevice? = {
        await LastReachedTVProbe.run(record: $0)
    }
    var isReachable: @Sendable (_ host: String, _ ports: [UInt16], _ timeout: TimeInterval) async -> Bool = {
        await LocalTCPProbe.anyReachable(host: $0, ports: $1, timeout: $2)
    }
    var isDenied: @Sendable () async -> Bool = { await LocalBonjourBrowse.isDenied() }
    var identify: @MainActor @Sendable (TVDevice) async -> TVDevice? = { candidate in
        switch candidate.platform {
        case .samsung: return try? await SamsungTizenAdapter(device: candidate).identify()
        case .lgWebOS: return try? await LGWebOSAdapter(device: candidate).identify()
        default: return nil
        }
    }
    /// Reads what a device says about itself, to recognise a Vestel TV.
    var vestelReply: @Sendable (SSDPResponse) async -> VestelTV? = { await VestelTVReader.read($0) }
    var vestelAddress: @Sendable (_ host: String) async -> VestelTV? = { await VestelTVReader.read(host: $0) }
    var panasonicAddress: @Sendable (_ host: String) async -> TVDevice? = {
        guard await LocalTCPProbe.isReachable(host: $0, port: UInt16(PanasonicTV.port), timeout: 1) else { return nil }
        return await PanasonicReader.find(host: $0)
    }
    var vizioAddress: @MainActor @Sendable (_ host: String) async -> TVDevice? = { await VizioSmartCastAdapter.probe(host: $0) }
    var philipsAddress: @MainActor @Sendable (_ host: String) async -> TVDevice? = {
        await PhilipsJointSpaceV1Adapter.probe(host: $0)
    }
    #if DEBUG
    /// Fire TV and Roku, which only Debug builds know.
    var triesUnfinishedBrands = true
    #endif
    var diagnose: @Sendable (_ host: String) async -> TVDiagnosticsReport = { await TVNetworkDiagnostics.probe(host: $0) }
}

@MainActor
@Observable
final class DiscoveryService {
    private(set) var devices: [TVDevice] = []
    private(set) var isSearching = false
    /// The widest kind of search couldn't be sent. This alone doesn't mean
    /// that Local Network is off: iOS only allows it to apps Apple approved.
    private(set) var automaticSearchLimited = false
    /// iOS itself said that Orbit may not use the local network.
    private(set) var localNetworkDenied = false
    // Set when a manual address failed: what actually answered, by protocol.
    private(set) var lastDiagnostics: TVDiagnosticsReport?
    // True when automatic search heard ANY SSDP responder on the network,
    // even ones Orbit cannot control — powers the honest empty state.
    private(set) var sawNetworkResponders = false
    // A TV Orbit recognised but can't control in this version.
    // The TV last connected to, kept in sync with the store so the
    // Reconnect card, pin badges and captions re-render reactively.
    private(set) var lastReachedRecord: LastReachedTVRecord? =
        LastReachedTVStore.load()
    var lastError: String?

    /// Refreshes the observable record from the store after a save.
    func refreshLastReachedRecord() {
        lastReachedRecord = LastReachedTVStore.load()
    }

    /// Clears the saved TV: no more probe on launch, no pin badge, and
    /// any placeholder row the scan added goes away.
    func forgetLastReachedTV() {
        LastReachedTVStore.clear()
        lastReachedRecord = nil
        found.removeSaved()
        devices.removeAll { $0.id.hasPrefix("saved-") }
    }

    @ObservationIgnored private let sources: DiscoverySources
    @ObservationIgnored private var found = DiscoveredTVList()

    init(sources: DiscoverySources = DiscoverySources()) {
        self.sources = sources
    }

    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var searchEpoch = 0
    /// One look per device, so several replies don't ask the same TV twice.
    @ObservationIgnored private var looks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored var onDevicesUpdated:
        (([TVDevice]) -> Void)?

    func startScan() {
        searchEpoch += 1
        let epoch = searchEpoch
        scanTask?.cancel()

        isSearching = true
        automaticSearchLimited = false
        localNetworkDenied = false
        lastError = nil
        lastDiagnostics = nil
        sawNetworkResponders = false
        cancelLooks()
        devices = []

        found = DiscoveredTVList()

        let savedRecord = lastReachedRecord
        let sources = sources
        scanTask = Task { [weak self] in
            // Every search runs at once and reports as it goes.
            async let broadcastSent = sources.broadcasts { [weak self] response in
                Task { @MainActor in
                    self?.receive(response, epoch: epoch)
                }
            }

            await withTaskGroup(of: Void.self) { group in
                group.addTask { [weak self] in
                    let device = await sources.savedTV(savedRecord)
                    await self?.receiveSaved(device, record: savedRecord, epoch: epoch)
                }
                for search in sources.services {
                    group.addTask { [weak self] in
                        for await device in search() {
                            await self?.receive(device, epoch: epoch)
                        }
                    }
                }
            }

            let couldBroadcast = await broadcastSent
            for look in self?.looks.values.map({ $0 }) ?? [] { await look.value }
            if let self, devices.isEmpty, isCurrentScan(epoch) {
                let denied = await sources.isDenied()
                if isCurrentScan(epoch) { localNetworkDenied = denied }
            }
            self?.finishScan(couldBroadcast: couldBroadcast, epoch: epoch)
        }
    }

    private func isCurrentScan(_ epoch: Int) -> Bool {
        searchEpoch == epoch && isSearching
    }

    private func receive(_ response: SSDPResponse, epoch: Int) {
        guard isCurrentScan(epoch) else { return }
        sawNetworkResponders = true

        guard let device = device(from: response) else { return lookCloser(response, epoch: epoch) }
        guard TVPlatformAvailability.isEnabled(device.platform) else { return }
        found.addBroadcast(device, response: response)
        showFoundDevices()
    }

    /// Vestel and Panasonic TVs are only recognised by what they say about
    /// themselves.
    private func lookCloser(_ response: SSDPResponse, epoch: Int) {
        let mayBePanasonic = PanasonicReader.isWorthReading(response)
        guard mayBePanasonic || VestelTVReader.isWorthReading(response),
              let host = response.location.host else { return }
        let key = "\(mayBePanasonic ? "panasonic" : "vestel")|\(host)"
        guard looks[key] == nil, looks.count < 8 else { return }
        let sources = sources
        looks[key] = Task { [weak self] in
            let device = mayBePanasonic
                ? await sources.panasonicAddress(host)
                : await sources.vestelReply(response)?.device
            guard let self, let device, isCurrentScan(epoch),
                  !found.devices.contains(where: { $0.host == device.host }) else { return }
            found.addService(device)
            showFoundDevices()
        }
    }

    private func cancelLooks() {
        looks.values.forEach { $0.cancel() }
        looks = [:]
    }

    private func receive(_ device: TVDevice, epoch: Int) {
        guard isCurrentScan(epoch) else { return }
        sawNetworkResponders = true

        guard TVPlatformAvailability.isEnabled(device.platform) else { return }
        found.addService(device)
        showFoundDevices()
    }

    private func receiveSaved(_ device: TVDevice?, record: LastReachedTVRecord?, epoch: Int) {
        // The user can forget the TV while it is being checked.
        guard isCurrentScan(epoch), let device, lastReachedRecord == record else { return }
        found.addSaved(device)
        showFoundDevices()
    }

    private func showFoundDevices() {
        if devices != found.devices { devices = found.devices }
    }

    private func finishScan(couldBroadcast: Bool, epoch: Int) {
        guard !Task.isCancelled, isCurrentScan(epoch) else { return }

        automaticSearchLimited = devices.isEmpty && !couldBroadcast

        if automaticSearchLimited {
            lastError =
                "Orbit couldn’t complete the search. Make sure the TV is on and on the same Wi-Fi, then scan again. If it still doesn’t appear, enter its TV address."
        }

        isSearching = false
        scanTask = nil
        onDevicesUpdated?(devices)
    }

    func stopScan() {
        searchEpoch += 1
        scanTask?.cancel()
        scanTask = nil
        cancelLooks()
        isSearching = false
    }

    // Reruns only the failed probes for the last diagnosed address and
    // refreshes the report — the sheet's "Try again" path.
    func retryDiagnostics() async {
        guard let report = lastDiagnostics else { return }

        stopScan()
        let epoch = searchEpoch
        isSearching = true
        defer { if searchEpoch == epoch { isSearching = false } }

        let updated = await TVNetworkDiagnostics.reprobe(
            previous: report
        )
        guard searchEpoch == epoch, !Task.isCancelled else { return }
        lastDiagnostics = updated
        lastError = updated.headline
    }

    private func addManualAndroidTV(host trimmed: String) -> TVDevice {
        var androidCandidate = TVDevice(
            id: "androidtv-\(trimmed)",
            name: "Android TV",
            platform: .androidTV,
            host: trimmed,
            port: 6466,
            capabilities: [
                .directionalNavigation,
                .touchpad,
                .power,
                .volume,
                .mute,
                .inputSelection,
                .playback,
                .channels
            ]
        )

        if let discoveredAlias = devices.first(
            where: {
                $0.platform == .androidTV &&
                $0.host == trimmed &&
                $0.id != androidCandidate.id
            }
        )?.id {
            androidCandidate.formDiscoveryAliases(
                [discoveredAlias]
            )
        }

        devices.removeAll {
            $0.id == androidCandidate.id
        }
        devices.append(androidCandidate)
        return androidCandidate
    }

    func addManualTV(host: String) async -> TVDevice? {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)

        guard isValidLocalIPv4Address(trimmed) else {
            lastError = "Enter a valid local IPv4 address, for example 192.168.1.24."
            return nil
        }

        stopScan()
        let epoch = searchEpoch
        isSearching = true
        localNetworkDenied = false
        lastError = nil
        lastDiagnostics = nil
        defer { if searchEpoch == epoch { isSearching = false } }

        let sources = sources
        let started = ProcessInfo.processInfo.systemUptime
        async let samsungAnswered = sources.isReachable(trimmed, [8001, 8002], 0.8)
        async let lgAnswered = sources.isReachable(trimmed, [3000, 3001], 0.8)

        var androidReachable = await sources.isReachable(trimmed, [6467, 6466], 1.2)

        // Generic Android TV boxes can take seconds to accept TCP after
        // waking, so they get a slower second check. A Samsung or LG TV that
        // already answered doesn't wait for it.
        let otherBrandAnswered: Bool
        if androidReachable {
            otherBrandAnswered = false
        } else {
            let (samsung, lg) = await (samsungAnswered, lgAnswered)
            otherBrandAnswered = samsung || lg
        }

        func checkWakingAndroid() async -> Bool {
            guard searchEpoch == epoch, !Task.isCancelled else { return false }
            let wait = started + 1.2 - ProcessInfo.processInfo.systemUptime
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
            guard searchEpoch == epoch, !Task.isCancelled else { return false }
            return await sources.isReachable(trimmed, [6467, 6466], 2.5)
        }

        if !androidReachable, !otherBrandAnswered {
            androidReachable = await checkWakingAndroid()
        }

        guard searchEpoch == epoch, !Task.isCancelled else { return nil }
        if androidReachable { return addManualAndroidTV(host: trimmed) }

        #if DEBUG
        if sources.triesUnfinishedBrands, TVPlatformAvailability.isEnabled(.fireTV) {
            let fireCandidate = TVDevice(
                id: "firetv-\(trimmed)",
                name: "Fire TV",
                platform: .fireTV,
                host: trimmed,
                port: 8080,
                capabilities: [
                    .directionalNavigation,
                    .touchpad,
                    .keyboard,
                    .power,
                    .volume,
                    .mute,
                    .appLaunching,
                    .playback
                ]
            )

            let fireTV = FireTVAdapter(
                device: fireCandidate
            )

            if await fireTV.probeWakeEndpoint() {
                guard searchEpoch == epoch, !Task.isCancelled else { return nil }
                devices.removeAll {
                    $0.id == fireCandidate.id
                }
                devices.append(fireCandidate)
                return fireCandidate
            }
        }

        #endif

        let (samsungReached, lgReached) = await (samsungAnswered, lgAnswered)

        guard searchEpoch == epoch, !Task.isCancelled else { return nil }
        // Early results can miss a TV that wakes during the Android
        // retry window. Recheck negative families concurrently.
        @Sendable func confirm(_ reached: Bool, _ ports: [UInt16]) async -> Bool {
            if reached { return !Task.isCancelled }
            return await sources.isReachable(trimmed, ports, 0.8)
        }
        async let samsungRetry = confirm(samsungReached, [8001, 8002])
        async let lgRetry = confirm(lgReached, [3000, 3001])
        let samsungReachable = await samsungRetry
        guard searchEpoch == epoch, !Task.isCancelled else { return nil }
        if samsungReachable {
            let samsungCandidate = TVDevice(
                id: "samsung-\(trimmed)",
                name: "Samsung TV",
                platform: .samsung,
                host: trimmed,
                port: 8002
            )

            if var identified = await sources.identify(samsungCandidate) {
                guard searchEpoch == epoch, !Task.isCancelled else { return nil }
                if let discoveredAlias = devices.first(
                    where: {
                        $0.platform == .samsung &&
                        $0.host == trimmed &&
                        $0.id != identified.id
                    }
                )?.id {
                    identified.formDiscoveryAliases(
                        [discoveredAlias]
                    )
                }

                devices.removeAll {
                    $0.id == identified.id
                }
                devices.append(identified)
                return identified
            }
        }

        guard searchEpoch == epoch, !Task.isCancelled else { return nil }
        let lgReachable = await lgRetry
        guard searchEpoch == epoch, !Task.isCancelled else { return nil }
        if lgReachable {
            let lgCandidate = TVDevice(
                id: "lg-\(trimmed)",
                name: "LG TV",
                platform: .lgWebOS,
                host: trimmed,
                port: 3001,
                capabilities: [
                    .directionalNavigation,
                    .touchpad,
                    .keyboard,
                    .power,
                    .volume,
                    .mute,
                    .inputSelection,
                    .appLaunching,
                    .playback,
                    .channels
                ]
            )

            if var identified = await sources.identify(lgCandidate) {
                guard searchEpoch == epoch, !Task.isCancelled else { return nil }
                if let discoveredAlias =
                    devices.first(
                        where: {
                            $0.platform == .lgWebOS &&
                            $0.host == trimmed &&
                            $0.id != identified.id
                        }
                    )?.id {
                    identified.formDiscoveryAliases(
                        [discoveredAlias]
                    )
                }

                devices.removeAll {
                    $0.id == identified.id
                }
                devices.append(identified)
                return identified
            }
        }

        // Another brand's port answered, but it wasn't that TV after all.
        // Give Android TV the slower check that was skipped above.
        if otherBrandAnswered, await checkWakingAndroid() {
            guard searchEpoch == epoch, !Task.isCancelled else { return nil }
            return addManualAndroidTV(host: trimmed)
        }
        guard searchEpoch == epoch, !Task.isCancelled else { return nil }

        if let vestel = await sources.vestelAddress(trimmed) {
            guard searchEpoch == epoch, !Task.isCancelled else { return nil }
            devices.removeAll { $0.id == vestel.id }
            devices.append(vestel.device)
            return vestel.device
        }
        guard searchEpoch == epoch, !Task.isCancelled else { return nil }

        if let panasonic = await sources.panasonicAddress(trimmed) {
            guard searchEpoch == epoch, !Task.isCancelled else { return nil }
            devices.removeAll { $0.id == panasonic.id }
            devices.append(panasonic)
            return panasonic
        }
        guard searchEpoch == epoch, !Task.isCancelled else { return nil }

        if let vizio = await sources.vizioAddress(trimmed) {
            guard searchEpoch == epoch, !Task.isCancelled else { return nil }
            devices.removeAll { $0.id == vizio.id }
            devices.append(vizio)
            return vizio
        }
        guard searchEpoch == epoch, !Task.isCancelled else { return nil }
        if let philips = await sources.philipsAddress(trimmed) {
            guard searchEpoch == epoch, !Task.isCancelled else { return nil }
            devices.removeAll { $0.id == philips.id }
            devices.append(philips)
            return philips
        }
        guard searchEpoch == epoch, !Task.isCancelled else { return nil }

        #if DEBUG
        if sources.triesUnfinishedBrands, TVPlatformAvailability.isEnabled(.roku) {
            let rokuCandidate = TVDevice(
                id: "roku-\(trimmed)",
                name: "Roku TV",
                platform: .roku,
                host: trimmed,
                port: 8060
            )

            let roku = RokuAdapter(device: rokuCandidate)

            do {
                _ = try await roku.connect()
                guard searchEpoch == epoch, !Task.isCancelled else { return nil }
                let connectedDevice = roku.device

                devices.removeAll { $0.id == connectedDevice.id }
                devices.append(connectedDevice)
                return connectedDevice
            } catch {
                // Continue to the generic unsupported result below.
            }
        }

        #endif

        // Every address looks empty while iOS keeps Orbit off the network.
        let denied = await sources.isDenied()
        guard searchEpoch == epoch, !Task.isCancelled else { return nil }
        if denied {
            localNetworkDenied = true
            lastError = TVConnectionProblem.localNetworkMessage
            return nil
        }

        // Nothing matched a supported protocol. Probe the address across
        // every protocol Orbit knows about and report what answered, so an
        // unsupported TV (Vestel/Daewoo, Roku, Fire TV, a legacy Android
        // box) is explained instead of failing silently.
        let report = await sources.diagnose(trimmed)
        guard searchEpoch == epoch, !Task.isCancelled else { return nil }
        lastDiagnostics = report
        lastError = report.headline
        return nil
    }

    private func device(from response: SSDPResponse) -> TVDevice? {
        guard let host = response.location.host else { return nil }

        let discoveryIdentity =
            response.canonicalUSN ??
            host.lowercased()

        switch response.platformHint {
        case .roku:
            return TVDevice(
                id: "roku-\(discoveryIdentity)",
                name: "Roku",
                platform: .roku,
                host: host,
                port: response.location.port ?? 8060,
                capabilities: [
                    .directionalNavigation,
                    .touchpad,
                    .keyboard,
                    .appLaunching,
                    .playback
                ]
            )

        case .samsung:
            return TVDevice(
                id: "samsung-\(discoveryIdentity)",
                name: "Samsung TV",
                platform: .samsung,
                host: host,
                port: 8002,
                capabilities: [
                    .directionalNavigation,
                    .touchpad,
                    .keyboard,
                    .power,
                    .volume,
                    .mute,
                    .inputSelection,
                    .appLaunching,
                    .playback,
                    .channels
                ]
            )

        case .lgWebOS:
            return TVDevice(
                id: "lg-\(discoveryIdentity)",
                name: "LG TV",
                platform: .lgWebOS,
                host: host,
                port: 3001,
                capabilities: [
                    .directionalNavigation,
                    .touchpad,
                    .keyboard,
                    .power,
                    .volume,
                    .mute,
                    .inputSelection,
                    .appLaunching,
                    .playback,
                    .channels
                ]
            )

        case .fireTV:
            return TVDevice(
                id: "firetv-\(discoveryIdentity)",
                name: "Fire TV",
                platform: .fireTV,
                host: host,
                port: 8080,
                capabilities: [
                    .directionalNavigation,
                    .touchpad,
                    .keyboard,
                    .power,
                    .volume,
                    .mute,
                    .appLaunching,
                    .playback
                ]
            )

        default:
            return nil
        }
    }

    private func isValidLocalIPv4Address(_ value: String) -> Bool {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }

        let octets = parts.compactMap { part -> Int? in
            guard !part.isEmpty,
                  part.count <= 3,
                  part.allSatisfy({ $0.isNumber }),
                  let number = Int(part),
                  (0...255).contains(number) else {
                return nil
            }

            return number
        }

        guard octets.count == 4 else { return false }

        if octets[0] == 10 { return true }
        if octets[0] == 172 && (16...31).contains(octets[1]) { return true }
        if octets[0] == 192 && octets[1] == 168 { return true }
        if octets[0] == 169 && octets[1] == 254 { return true }
        if octets[0] == 100 && (64...127).contains(octets[1]) { return true }

        return false
    }
}

@MainActor
@Observable
final class PurchaseManager {
    nonisolated static let weeklyID = "orbit.weekly"
    nonisolated static let monthlyID = "orbit.monthly"
    nonisolated static let yearlyID = "orbit.yearly"
    nonisolated static let lifetimeID = "orbit.lifetime"

    /// Plans shown on the paywall, in display order. Monthly is no longer
    /// offered to new subscribers but stays in entitlement checks so an
    /// existing subscriber keeps Pro. Lifetime is a one-time non-consumable
    /// that unlocks the same Pro entitlement forever.
    nonisolated static let paywallPlanIDs = [yearlyID, weeklyID, lifetimeID]
    nonisolated static let proProductIDs = [
        weeklyID,
        monthlyID,
        yearlyID,
        lifetimeID
    ]

    /// Products that renew. Lifetime is excluded: it never renews.
    nonisolated static let subscriptionProductIDs = [
        weeklyID,
        monthlyID,
        yearlyID
    ]

    static let loadFailedMessage =
        "Couldn’t load prices. Check your connection and try again."

    private(set) var products: [Product] = []
    private(set) var isPremium = false
    private(set) var activeProductID: String?
    /// The user owns the orbit.lifetime non-consumable.
    private(set) var hasLifetime = false
    /// The user has a subscription that is currently active (not expired,
    /// not revoked, not upgraded).
    private(set) var hasActiveSubscription = false
    /// The user owns Lifetime but a subscription will still charge them.
    private(set) var paysBesidesLifetime = false
    /// When the active weekly free trial (introductory offer) ends, so
    /// the app can warn before the first charge.
    private(set) var trialEndDate: Date?
    /// The free days before Weekly's first charge.
    var isInWeeklyTrial: Bool {
        trialEndDate != nil && activeProductID == Self.weeklyID
    }
    private(set) var entitlementsResolved = false
    private(set) var isLoading = false
    private(set) var isPurchasing = false
    /// The plan waiting for someone else's approval, such as a parent.
    private(set) var pendingProductID: String?
    /// The last try to load prices brought back nothing.
    private(set) var productsUnavailable = false
    var errorMessage: String?

    @ObservationIgnored private var updatesTask: Task<Void, Never>?
    /// The newest question to the App Store, and the newest one answered.
    @ObservationIgnored private var asked = 0
    @ObservationIgnored private var published = 0
    /// The App Store's last answer, for when it doesn't give a new one.
    @ObservationIgnored private var lastAnswer: [OwnedPurchase]?
    /// Apple's list has no time limit of its own.
    @ObservationIgnored private let answerLimit: TimeInterval
    /// Questions without an answer yet, oldest first.
    @ObservationIgnored private var open: [(number: Int, question: Task<[OwnedPurchase], Never>)] = []
    static let mostQuestions = 3
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private let sleep: @MainActor (TimeInterval) async throws -> Void
    @ObservationIgnored var onEntitlementsChanged: (() -> Void)?
    @ObservationIgnored private var expiryTask: Task<Void, Never>?
    @ObservationIgnored private let owned: @MainActor () async -> [OwnedPurchase]
    /// The newest purchase of one product, also when it was refunded.
    @ObservationIgnored private let latest: @MainActor (String) async -> OwnedPurchase?
    /// What was just bought, by product. Apple can take a moment to list it.
    @ObservationIgnored private var justBought: [String: OwnedPurchase] = [:]

    init() {
        owned = Self.ownedPurchases
        latest = Self.latestPurchase
        answerLimit = 10
        now = { .now }
        sleep = { try await Task.sleep(for: .seconds($0)) }
        #if DEBUG
        // The App Store can stay silent, such as on a new simulator.
        isPremium = UserDefaults.standard.bool(forKey: AppSettings.Keys.premiumOverride)
        // The switch decides, so nothing has to wait for the App Store.
        entitlementsResolved = isPremium
        #endif
        updatesTask = observeTransactions()
        Task { await refresh() }
    }

    /// For tests, which say what is owned instead of asking the App Store.
    init(
        answerLimit: TimeInterval = 10,
        latest: @escaping @MainActor (String) async -> OwnedPurchase? = { _ in nil },
        now: @escaping @MainActor () -> Date = { .now },
        sleep: @escaping @MainActor (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) },
        owned: @escaping @MainActor () async -> [OwnedPurchase]
    ) {
        self.now = now
        self.sleep = sleep
        self.owned = owned
        self.latest = latest
        self.answerLimit = answerLimit
    }

    deinit {
        updatesTask?.cancel()
        expiryTask?.cancel()
    }

    func refresh() async {
        // A slow price request must not overwrite another refresh or
        // temporarily hide an already verified entitlement.
        guard !isLoading else {
            await refreshEntitlements()
            return
        }
        isLoading = true
        errorMessage = nil
        productsUnavailable = false
        defer { isLoading = false }

        // Current entitlements are locally verifiable and must not depend
        // on a successful product-catalog request. Orbit is a LAN remote, so
        // an active subscriber may legitimately launch without internet.
        await refreshEntitlements()

        do {
            let loaded = try await Product.products(for: Self.paywallPlanIDs)

            // Keep the paywall order: yearly, weekly, lifetime.
            products = Self.paywallPlanIDs.compactMap { id in
                loaded.first { $0.id == id }
            }
            productsUnavailable = products.isEmpty
        } catch {
            OrbitDiagnostics.shared.recordPurchaseFailure(
                operation: "load_products"
            )
            productsUnavailable = products.isEmpty
            errorMessage = Self.loadFailedMessage
        }
    }

    @discardableResult
    func purchase(_ product: Product) async -> Bool {
        guard !isPurchasing, Self.proProductIDs.contains(product.id) else { return false }

        isPurchasing = true
        pendingProductID = nil
        errorMessage = nil
        defer { isPurchasing = false }

        do {
            let result = try await product.purchase()

            switch result {
            case .success(let verification):
                let transaction = try Self.verified(verification)
                await bought(Self.purchase(transaction))
                await transaction.finish()
                return isPremium

            case .pending:
                pendingProductID = product.id
                return false

            case .userCancelled:
                return false

            @unknown default:
                return false
            }
        } catch {
            OrbitDiagnostics.shared.recordPurchaseFailure(
                operation: "purchase"
            )
            errorMessage =
                "The purchase didn’t finish. Please try again."
            return false
        }
    }

    func restore() async {
        guard !isPurchasing else { return }

        isPurchasing = true
        errorMessage = nil
        defer { isPurchasing = false }

        do {
            try await AppStore.sync()
            await refreshEntitlements()

            if !isPremium {
                errorMessage =
                    "No Orbit Pro purchase found on this Apple Account."
            }
        } catch StoreKitError.userCancelled {
            return
        } catch {
            OrbitDiagnostics.shared.recordPurchaseFailure(
                operation: "restore"
            )
            errorMessage =
                "Couldn’t restore purchases. Check your connection and try again."
        }
    }

    func product(id: String) -> Product? {
        products.first { $0.id == id }
    }

    func refreshForForeground() async {
        if products.isEmpty {
            await refresh()
        } else {
            await refreshEntitlements()
        }
    }

    /// Returns with the App Store's answer, or without one after `answerLimit`.
    func refreshEntitlements() async {
        // Questions don't wait for each other: one that is never answered
        // would hold up every later one.
        asked += 1
        let number = asked
        let question = Task { await everythingOwned() }
        open.append((number, question))
        // The oldest is the most likely to be answered next, and the newest
        // knows the most. The ones in between are given up.
        while open.count > Self.mostQuestions { open.remove(at: 1).question.cancel() }
        await withCheckedContinuation { continuation in
            var waiting: CheckedContinuation<Void, Never>? = continuation
            let limit = Task { @MainActor in
                do { try await sleep(answerLimit) } catch { return }
                if number > published {
                    // Silence is not a no. What ran out since then still ends.
                    OrbitDiagnostics.shared.recordPurchaseFailure(operation: "entitlements_timeout")
                    if let lastAnswer { publish(lastAnswer, isNew: false) }
                }
                waiting?.resume()
                waiting = nil
                // Nobody waits any longer, but a late answer still counts.
                guard !question.isCancelled else { return }
                do { try await sleep(answerLimit * 5) } catch { return }
                question.cancel()
                open.removeAll { $0.number == number }
            }
            Task { @MainActor in
                let answer = await question.value
                open.removeAll { $0.number == number }
                // Whoever asked still waits for the time limit, not for nothing.
                if question.isCancelled { return }
                limit.cancel()
                // A cancelled question brings back a list with gaps. An older
                // answer never replaces a newer one, such as one from before a
                // purchase or a refund.
                if number > published {
                    published = number
                    lastAnswer = answer
                    publish(answer, isNew: true)
                }
                waiting?.resume()
                waiting = nil
            }
        }
    }

    private func everythingOwned() async -> [OwnedPurchase] {
        let before = (lastAnswer ?? []) + justBought.values
        var answer = await owned()
        // Something that was owned a moment ago and simply isn't listed: Apple
        // is asked about it by name, so a gap in the list doesn't end Pro.
        let listed = Set(answer.map(\.productID))
        let missing = Set(before.filter { ProAccess([$0], at: now()).isPro }.map(\.productID)).subtracting(listed)
        for productID in missing {
            if let still = await latest(productID) { answer.append(still) }
        }
        return answer
    }

    /// Keeps a purchase Apple just verified until Apple lists it itself.
    func bought(_ purchase: OwnedPurchase) async {
        justBought[purchase.productID] = purchase
        // Apple signed it. The customer doesn't wait for the full list.
        publish(lastAnswer ?? [], isNew: false)
        await refreshEntitlements()
    }

    /// Apple reports a purchase made elsewhere, such as one a parent approved,
    /// a renewal or a refund. It is signed, so Pro starts even when the full
    /// list stays silent.
    func heard(of purchase: OwnedPurchase) async {
        if ProAccess([purchase], at: now()).isPro { return await bought(purchase) }
        // Refunded, ended, or replaced by another plan.
        justBought[purchase.productID] = nil
        await refreshEntitlements()
    }

    private func publish(_ answer: [OwnedPurchase], isNew: Bool) {
        let wasPremium = isPremium
        let wasResolved = entitlementsResolved
        var purchases = answer
        if isNew { answer.forEach { justBought[$0.productID] = nil } }
        purchases += justBought.values
        let access = ProAccess(purchases, at: now())

        var active = access.isPro
        #if DEBUG
        if UserDefaults.standard.bool(
            forKey: AppSettings.Keys.premiumOverride
        ) {
            active = true
        }
        #endif

        isPremium = active
        hasLifetime = access.hasLifetime
        hasActiveSubscription = access.hasActiveSubscription
        paysBesidesLifetime = access.paysBesidesLifetime
        trialEndDate = access.trialEnds
        activeProductID = access.activeProductID

        // A stored trial-banner dismissal belongs to the trial it was
        // made in (its end timestamp). Once a new trial ends on a new
        // date, clear it so the banner can appear for the new trial.
        if let trialEnd = access.trialEnds,
           let stored = UserDefaults.standard.object(
                forKey: AppSettings.Keys.trialBannerDismissedFor
           ) as? Double,
           stored != 0,
           stored != trialEnd.timeIntervalSince1970 {
            UserDefaults.standard.removeObject(
                forKey: AppSettings.Keys.trialBannerDismissedFor
            )
        }

        entitlementsResolved = true
        lookAgain(at: access.changes)

        if let pendingProductID, access.productIDs.contains(pendingProductID) {
            self.pendingProductID = nil
        }
        if wasPremium != isPremium || !wasResolved {
            onEntitlementsChanged?()
        }
    }

    /// Looks again when a purchase runs out while Orbit is open.
    private func lookAgain(at date: Date?) {
        expiryTask?.cancel()
        expiryTask = nil
        guard let date else { return }
        // In steps of a day at most, in case the clock is changed meanwhile.
        let wait = min(max(date.timeIntervalSince(now()), 0) + 0.5, 86_400)
        expiryTask = Task { [weak self, sleep] in
            do { try await sleep(wait) } catch { return }
            // Its own task: the refresh replaces, and so cancels, this one.
            Task { await self?.refreshEntitlements() }
        }
    }

    /// Only what Apple signed counts.
    private static func ownedPurchases() async -> [OwnedPurchase] {
        var transactions: [StoreKit.Transaction] = []
        for await result in Transaction.currentEntitlements {
            if let transaction = try? verified(result) { transactions.append(transaction) }
        }
        let hasLifetime = transactions.contains { $0.productID == lifetimeID }
        var purchases: [OwnedPurchase] = []
        for transaction in transactions {
            purchases.append(await purchase(transaction, besidesLifetime: hasLifetime))
        }
        return purchases
    }

    private static func latestPurchase(of productID: String) async -> OwnedPurchase? {
        guard let result = await Transaction.latest(for: productID),
              let transaction = try? verified(result) else { return nil }
        return await purchase(transaction)
    }

    private static func purchase(
        _ transaction: StoreKit.Transaction, besidesLifetime: Bool = false, asksForStatus: Bool = true
    ) async -> OwnedPurchase {
        var purchase = OwnedPurchase(
            productID: transaction.productID, expires: transaction.expirationDate,
            isRevoked: transaction.revocationDate != nil, isUpgraded: transaction.isUpgraded,
            isTrial: transaction.offerType == .introductory
        )
        // Asking for the status can take a while without internet, so nobody
        // waits for it who doesn't need it.
        let hasEnded = transaction.expirationDate.map { $0 <= .now } ?? false
        guard asksForStatus, subscriptionProductIDs.contains(transaction.productID), hasEnded || besidesLifetime,
              let status = await transaction.subscriptionStatus,
              // Unknown counts as renewing: a needless warning beats a surprise charge.
              case .verified(let renewal) = status.renewalInfo else { return purchase }
        purchase.renews = renewal.willAutoRenew
        // When a payment fails, Apple keeps the subscription going for a few
        // days while it tries again.
        if status.state == .inGracePeriod, let end = renewal.gracePeriodExpirationDate {
            purchase.expires = max(end, transaction.expirationDate ?? end)
        }
        return purchase
    }

    private func observeTransactions() -> Task<Void, Never> {
        Task { [weak self] in
            for await update in Transaction.updates {
                guard let self else { return }
                if let transaction = try? Self.verified(update),
                   Self.proProductIDs.contains(transaction.productID) {
                    await self.heard(of: Self.purchase(transaction, asksForStatus: false))
                    await transaction.finish()
                    if self.pendingProductID == transaction.productID {
                        self.pendingProductID = nil
                    }
                }
            }
        }
    }

    private static func verified<T>(_ result: VerificationResult<T>) throws -> T {
        switch result {
        case .verified(let safe): return safe
        case .unverified: throw StoreError.failedVerification
        }
    }

    enum StoreError: Error {
        case failedVerification
    }
}

/// Saved settings that may come from a newer Orbit or be damaged.
enum SavedSettings {
    /// What can't be read is set aside before the next change replaces it.
    static func read<Value: Decodable>(_ type: Value.Type, forKey key: String, in defaults: UserDefaults = .standard) -> Value? {
        guard let stored = defaults.object(forKey: key) else { return nil }
        if let data = stored as? Data, let value = try? JSONDecoder().decode(type, from: data) { return value }
        let copy = key + ".unreadable"
        if defaults.object(forKey: copy) == nil { defaults.set(stored, forKey: copy) }
        return nil
    }
}

@MainActor
@Observable
final class RemoteCustomizationStore {
    var preferences: RemoteCustomizationPreferences {
        didSet { persist() }
    }

    init() {
        preferences = SavedSettings.read(
            RemoteCustomizationPreferences.self, forKey: AppSettings.Keys.remoteCustomization
        ) ?? RemoteCustomizationPreferences()
    }

    func setDefaultMode(_ mode: RemoteControlMode) {
        preferences.defaultMode = mode
    }

    func setShowInput(_ value: Bool) {
        preferences.showInput = value
    }

    func setShowPlayback(_ value: Bool) {
        preferences.showPlayback = value
    }

    func setShowKeyboard(_ value: Bool) {
        preferences.showKeyboard = value
    }

    func setShowApps(_ value: Bool) {
        preferences.showApps = value
    }

    func reset() {
        preferences = RemoteCustomizationPreferences()
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(preferences) else { return }
        UserDefaults.standard.set(data, forKey: AppSettings.Keys.remoteCustomization)
    }
}

@MainActor
@Observable
final class RemoteFavoritesStore {
    private(set) var favoritesByDevice: [String: [RemoteFavorite]] = [:]

    init() {
        favoritesByDevice = SavedSettings.read(
            [String: [RemoteFavorite]].self, forKey: AppSettings.Keys.remoteFavorites
        ) ?? [:]
    }

    func favorites(
        for deviceID: String,
        kind: RemoteFavoriteKind
    ) -> [RemoteFavorite] {
        (favoritesByDevice[deviceID] ?? []).filter { $0.kind == kind }
    }

    func contains(
        deviceID: String,
        kind: RemoteFavoriteKind,
        targetID: String
    ) -> Bool {
        favoritesByDevice[deviceID]?.contains {
            $0.kind == kind && $0.targetID == targetID
        } ?? false
    }

    func toggle(
        deviceID: String,
        favorite: RemoteFavorite
    ) {
        var items = favoritesByDevice[deviceID] ?? []

        if let index = items.firstIndex(where: {
            $0.kind == favorite.kind && $0.targetID == favorite.targetID
        }) {
            items.remove(at: index)
        } else {
            items.append(favorite)
        }

        favoritesByDevice[deviceID] = items
        persist()
    }

    /// Adds what isn't there yet and leaves the rest alone.
    func add(_ items: [RemoteFavorite], for deviceID: String) {
        let old = favoritesByDevice[deviceID] ?? []
        let new = items.filter { item in !old.contains { $0.id == item.id } }
        guard !new.isEmpty else { return }
        favoritesByDevice[deviceID] = old + new
        persist()
    }

    func migrate(from oldDeviceID: String, to newDeviceID: String) {
        guard oldDeviceID != newDeviceID,
              let oldItems = favoritesByDevice.removeValue(forKey: oldDeviceID) else {
            return
        }

        var newItems = favoritesByDevice[newDeviceID] ?? []

        for item in oldItems where !newItems.contains(item) {
            newItems.append(item)
        }

        favoritesByDevice[newDeviceID] = newItems
        persist()
    }

    func removeAll(for deviceID: String) {
        guard favoritesByDevice.removeValue(forKey: deviceID) != nil else { return }
        persist()
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(favoritesByDevice) else { return }
        UserDefaults.standard.set(data, forKey: AppSettings.Keys.remoteFavorites)
    }
}

// Tracks attempted native presses for one transport session. Insert before
// sending: a timed-out write could still have reached the television.
struct NativePressLedger {
    private(set) var commands: Set<RemoteCommand> = []

    mutating func begin(_ command: RemoteCommand) -> Bool {
        commands.insert(command).inserted
    }

    func contains(_ command: RemoteCommand) -> Bool {
        commands.contains(command)
    }

    mutating func released(_ command: RemoteCommand) {
        commands.remove(command)
    }

    mutating func drain() -> Set<RemoteCommand> {
        let held = commands
        commands.removeAll()
        return held
    }
}

/// The last presses made while Orbit reconnects to a TV. They're sent if the
/// connection returns quickly, and forgotten if it doesn't, so a press never
/// reaches the TV long after it was made.
struct HeldPresses {
    static let lifetime: TimeInterval = 1.5
    static let limit = 2

    private var deviceID: String?
    private var presses: [(command: RemoteCommand, time: TimeInterval)] = []

    /// Returns whether the press is kept. Power never is: sent late, it could
    /// turn off a TV that has just turned on. Number keys aren't either: the
    /// last two digits of 123 are another channel.
    @discardableResult
    mutating func hold(_ command: RemoteCommand, for deviceID: String, at time: TimeInterval) -> Bool {
        guard command != .power, command.digit == nil else { return false }
        if self.deviceID != deviceID { clear() }
        self.deviceID = deviceID
        presses.append((command, time))
        presses = Array(presses.suffix(Self.limit))
        return true
    }

    /// The presses that are still fresh, oldest first. Each is given once.
    mutating func take(for deviceID: String, at time: TimeInterval) -> [RemoteCommand] {
        defer { clear() }
        guard self.deviceID == deviceID else { return [] }
        return presses.filter { time - $0.time <= Self.lifetime }.map { $0.command }
    }

    mutating func clear() {
        deviceID = nil
        presses = []
    }
}

@MainActor
final class RemoteCommandQueue {
    private var tail: Task<Void, Never>?
    private var pendingCoalescedCommands:
        Set<RemoteCommand> = []
    private var generation = 0
    private var cancellations: [UUID: () -> Void] = [:]
    private let now: () -> TimeInterval
    private var waiting: [RemoteCommand: Int] = [:]
    /// Number keys pressed one after the other make one channel number.
    private var numberRun = 0
    private var isInNumber = false
    private var brokenNumber: Int?

    init(now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.now = now
    }

    /// Follows the command's own rules, unless it is a release of a held
    /// button, which always goes out. Returns whether the press was taken.
    @discardableResult
    func enqueue(
        command: RemoteCommand,
        coalescing: Bool,
        isRelease: Bool = false,
        _ operation: @escaping @MainActor () async -> Void
    ) -> Bool {
        let policy = isRelease ? nil : RemoteCommandPolicy.of(command)
        if let policy, waiting[command, default: 0] >= policy.mostWaiting { return false }
        // Only long-press repeat ticks are coalesced. Normal taps are kept,
        // unless a slow TV leaves them waiting past their time.
        if coalescing,
           pendingCoalescedCommands.contains(
               command
           ) {
            return false
        }

        if coalescing {
            pendingCoalescedCommands.insert(
                command
            )
        }

        let previous = tail
        let currentGeneration = generation
        let deadline = policy.map { now() + $0.lifetime }
        var number: Int?
        if command.digit != nil {
            if !isInNumber { numberRun += 1 }
            isInNumber = true
            number = numberRun
        } else if !isRelease {
            isInNumber = false
        }
        waiting[command, default: 0] += 1

        let id = UUID()
        let next = Task { @MainActor [weak self] in
            if let previous {
                await previous.value
            }

            guard let self else { return }

            defer {
                self.cancellations.removeValue(forKey: id)
                if self.cancellations.isEmpty { self.isInNumber = false }
                if self.generation ==
                    currentGeneration,
                   coalescing {
                    self.pendingCoalescedCommands.remove(
                        command
                    )
                }
            }

            guard !Task.isCancelled,
                  self.generation ==
                    currentGeneration else {
                return
            }
            if self.waiting[command, default: 0] > 0 { self.waiting[command]? -= 1 }
            // 23 is another channel than 123, so the rest goes too.
            if let number, number == self.brokenNumber { return }
            if let deadline, self.now() > deadline {
                if number != nil { self.brokenNumber = number }
                return
            }

            await operation()
        }

        cancellations[id] = { next.cancel() }
        tail = next
        return true
    }

    /// `lifetime` limits the wait for earlier commands, not the work itself.
    func enqueueAndWait(
        lifetime: TimeInterval? = nil,
        _ operation: @escaping @MainActor () async throws -> Void
    ) async throws {
        try Task.checkCancellation()
        isInNumber = false
        let previous = tail
        let currentGeneration = generation
        let deadline = lifetime.map { now() + $0 }

        let id = UUID()
        let resultTask = Task {
            @MainActor () -> Result<Void, Error> in
            defer { self.cancellations.removeValue(forKey: id) }

            if let previous {
                await previous.value
            }

            guard !Task.isCancelled,
                  self.generation == currentGeneration else {
                return .failure(CancellationError())
            }
            if let deadline, self.now() > deadline { return .failure(CancellationError()) }

            do {
                try await operation()
                guard !Task.isCancelled, self.generation == currentGeneration else {
                    return .failure(CancellationError())
                }
                return .success(())
            } catch {
                guard !Task.isCancelled, self.generation == currentGeneration else {
                    return .failure(CancellationError())
                }
                return .failure(error)
            }
        }

        cancellations[id] = { resultTask.cancel() }
        tail = Task { @MainActor in
            _ = await resultTask.value
        }

        let result = await withTaskCancellationHandler {
            await resultTask.value
        } onCancel: {
            resultTask.cancel()
        }
        guard !Task.isCancelled, generation == currentGeneration else {
            throw CancellationError()
        }
        switch result {
        case .success:
            return
        case .failure(let error):
            throw error
        }
    }

    func cancel() {
        generation += 1
        for cancel in cancellations.values { cancel() }
        cancellations.removeAll()
        // Preserve the ordering barrier until an already-running operation
        // finishes, even if the vendor transport ignores cancellation.
        pendingCoalescedCommands.removeAll()
        waiting.removeAll()
        isInNumber = false
    }

    func waitUntilIdle() async {
        await tail?.value
    }
}

/// A few more seconds after the user leaves Orbit.
@MainActor
private final class BackgroundTime {
    private var task = UIBackgroundTaskIdentifier.invalid

    init() {
        task = UIApplication.shared.beginBackgroundTask { [weak self] in
            MainActor.assumeIsolated { self?.end() }
        }
    }

    func end() {
        guard task != .invalid else { return }
        UIApplication.shared.endBackgroundTask(task)
        task = .invalid
    }
}

@MainActor
@Observable
final class AppModel {
    var connectionState: TVConnectionState = .connecting
    var currentCapabilities: Set<TVCapability> = []
    private var known = TVKnownState()
    /// Everything known about the current TV, and how well.
    var knownState: TVKnownState { known.deviceID == currentDevice?.id ? known : TVKnownState() }
    /// Only what the TV itself said during this connection.
    var liveTVState: TVLiveState { knownState.confirmed }
    /// What happened lately, for Share Diagnostics.
    @ObservationIgnored private(set) var log = TVEventLog()
    /// How far the last attempt to connect came, for Share Diagnostics.
    @ObservationIgnored private(set) var connectionReport: TVConnectionReport?
    /// Why there is no connection. Nil while there is one.
    private(set) var connectionProblem: TVConnectionProblem?
    var pairingRequirement: TVPairingRequirement = .none
    var lastControlError: String?

    /// Number of remote commands currently in flight to the TV —
    /// drives the Remote screen's thin in-flight indicator. Commands
    /// run serially on the queue, so this only exceeds zero while an
    /// adapter send is actually executing.
    private(set) var commandInFlightCount = 0

    /// Presses the TV has taken since Orbit opened.
    private(set) var deliveredPresses = 0

    /// Pro is offered once, after the remote has worked. Until Apple has
    /// answered, this customer may already own it.
    var mayOfferPro: Bool {
        deliveredPresses > 0 && connectionState == .connected && nativeHoldGestures.isEmpty &&
            commandInFlightCount == 0 && purchases.entitlementsResolved && !purchases.isPremium &&
            !UserDefaults.standard.bool(forKey: AppSettings.Keys.postPairingPaywallShown)
    }

    /// Monotonic counter bumped on every failed remote command —
    /// drives the Remote screen's error toast even when consecutive
    /// failures carry the same message (an unchanged `lastControlError`
    /// wouldn't re-trigger an `onChange`).
    private(set) var controlFailureCount = 0

    /// The command whose send last failed — the Remote screen's error
    /// toast Retry button resends it once. Cleared when a command
    /// succeeds; never set for launch/input-switch failures, so those
    /// toasts simply offer dismissal.
    private(set) var lastFailedCommand: RemoteCommand?

    /// When each saved TV last connected, keyed by device ID.
    private(set) var lastConnectedDates: [String: Date] = [:]

    /// TVs an older version of Orbit paired. Only that version wrote this
    /// list, and some of its TVs have no connection date yet.
    @ObservationIgnored private var olderPairedIDs =
        UserDefaults.standard.stringArray(forKey: AppSettings.Keys.pairedHistoryIDs) ?? []

    var proGateRequested = false

    let deviceStore = DeviceStore()
    let discovery = DiscoveryService()
    let purchases: PurchaseManager
    let customization = RemoteCustomizationStore()
    let favorites = RemoteFavoritesStore()

    @ObservationIgnored private var adapter: TVControlling?
    @ObservationIgnored private var connectTask: Task<Void, Never>?
    @ObservationIgnored private var reconnectTask: Task<Void, Never>?
    @ObservationIgnored private var eventTask: Task<Void, Never>?
    @ObservationIgnored private let networkMonitor = NWPathMonitor()
    @ObservationIgnored private let networkMonitorQueue =
        DispatchQueue(label: "Orbit.NetworkMonitor")
    @ObservationIgnored private var reconnectAttempt = 0
    @ObservationIgnored private var networkAvailable: Bool?
    @ObservationIgnored private var repairRequiredDeviceID: String?
    @ObservationIgnored private var lastRecovery: [String: (date: Date, count: Int)] = [:]
    @ObservationIgnored private var stateTask: Task<Void, Never>?
    @ObservationIgnored private var openingApp: String?
    /// Lets tests stand in for the TVs.
    @ObservationIgnored var makeAdapter: (TVDevice, String?) -> TVControlling = {
        TVAdapterFactory.makeAdapter(for: $0, expectedIdentity: $1)
    }
    @ObservationIgnored var checkAddress: @Sendable (String, UInt16) async -> TVAddressAnswer = {
        await LocalTCPProbe.answer(host: $0, port: $1, timeout: 0.8)
    }
    /// Asks a TV who it is: at a new address, anywhere, or before choosing it.
    @ObservationIgnored var identifySaved: @MainActor (TVDevice, String) async -> TVDevice? = {
        await TVReconnectDiscovery.identify(candidate: $0, expectedID: $1)
    }
    @ObservationIgnored var findMoved: @MainActor (TVDevice, String) async -> TVDevice? = {
        await TVReconnectDiscovery.find(saved: $0, expectedID: $1)
    }
    @ObservationIgnored var identifyNew: @MainActor (TVDevice) async -> TVDevice? = {
        await TVReconnectDiscovery.identify($0)
    }
    @ObservationIgnored var wake: @Sendable ([String]) async -> TVWakeResult = {
        await TVWakeOnLAN.shared.wake(addresses: $0)
    }
    @ObservationIgnored private var requestedWakeDeviceID: String?
    /// The TV that is asking its viewer to allow Orbit, though it was paired.
    private var approvalPromptDeviceID: String?
    @ObservationIgnored private var lastWakeAttempt: [String: Date] = [:]
    @ObservationIgnored private var isForeground = true
    @ObservationIgnored private var connectingDeviceID: String?
    @ObservationIgnored private var entitlementTask: Task<Void, Never>?
    @ObservationIgnored private var wasBackgrounded = false
    private var transientSelectedDevice: TVDevice?
    private var pendingProCandidate: TVDevice?
    @ObservationIgnored private var pendingFreeVerification:
        (freeDeviceID: String, candidateDeviceID: String)?
    @ObservationIgnored private let commandQueue = RemoteCommandQueue()
    @ObservationIgnored private var heldPresses = HeldPresses()
    @ObservationIgnored private var shortcutTask: Task<Void, Error>?
    @ObservationIgnored private var runningShortcut:
        (id: UUID, action: TVShortcutAction, deviceID: String, task: Task<Void, Error>)?
    @ObservationIgnored private let shortcutSession = TVShortcutSession()

    /// The app and its shortcuts share one model, whichever starts first.
    static let shared: AppModel = {
        #if DEBUG
        // Tests start the app itself, too. It must not reach for the real App
        // Store: the test store only works when it is the first one asked.
        if isUnderTest { return AppModel(purchases: PurchaseManager(owned: { [] })) }
        #endif
        return AppModel()
    }()

    #if DEBUG
    nonisolated static let isUnderTest = ["XCTestConfigurationFilePath", "XCTestBundlePath"]
        .contains { ProcessInfo.processInfo.environment[$0] != nil }
    #endif
    @ObservationIgnored private var nativeHoldGestures: [UUID: RemoteCommand] = [:]
    /// A press held longer than this has lost its finger. No list or volume
    /// takes that long, and nothing may repeat forever.
    static let longestHold: TimeInterval = 30
    /// Tests don't wait that long.
    @ObservationIgnored var holdLimit = AppModel.longestHold
    /// How often a TV that reports nothing by itself is asked again while the
    /// remote is on screen. Someone may be using the TV's own remote.
    @ObservationIgnored var stateInterval: TimeInterval = 30
    @ObservationIgnored private var sessionEpoch = 0
    /// The connection the last real press went to. A held button repeats only
    /// there, never on a TV that was chosen while the finger was down.
    @ObservationIgnored private var pressEpoch: Int?
    @ObservationIgnored private var selectionRequest = 0
    @ObservationIgnored private var pairingAttempt: UUID?
    @ObservationIgnored private var backgroundDisconnect: Task<Void, Never>?

    private func invalidateSession() {
        sessionEpoch += 1
        approvalPromptDeviceID = nil
        pairingAttempt = nil
        commandQueue.cancel()
        nativeHoldGestures.removeAll()
        stateTask?.cancel()
        stateTask = nil
        openingApp = nil
        known.lostContact()
        lastFailedCommand = nil
    }

    private func ownsSession(epoch: Int) -> Bool {
        isForeground && !Task.isCancelled && sessionEpoch == epoch
    }

    private func ownsSession(_ candidate: TVControlling, epoch: Int) -> Bool {
        isForeground && !Task.isCancelled &&
            sessionEpoch == epoch && adapter === candidate
    }

    init(purchases: PurchaseManager = PurchaseManager()) {
        self.purchases = purchases
        KeychainStore.prepareForCurrentInstall()
        deviceStore.ensureAvailableSelection()
        purchases.onEntitlementsChanged = { [weak self] in
            self?.entitlementsChanged()
        }

        if let storedDates = UserDefaults.standard.dictionary(
            forKey: AppSettings.Keys.lastConnectedAt
        ) as? [String: Double] {
            lastConnectedDates = storedDates.mapValues {
                Date(timeIntervalSince1970: $0)
            }
        }

        let storedFreeID =
            UserDefaults.standard.string(
                forKey:
                    AppSettings.Keys.freeDeviceID
            )
        let storedFreeDevice =
            deviceStore.devices.first {
                $0.id == storedFreeID
            }

        if !deviceStore.hasUnreadableSavedDevices,
           (storedFreeID == nil ||
            storedFreeDevice == nil ||
            storedFreeDevice.map({
                !TVPlatformAvailability.isEnabled(
                    $0.platform
                )
            }) == true) {
            if let selectedID =
                    deviceStore.selectedDeviceID {
                UserDefaults.standard.set(
                    selectedID,
                    forKey:
                        AppSettings.Keys.freeDeviceID
                )
            } else {
                UserDefaults.standard.removeObject(
                    forKey:
                        AppSettings.Keys.freeDeviceID
                )
            }
        }

        networkMonitor.pathUpdateHandler = {
            [weak self] path in

            let available = path.status == .satisfied
            Task { @MainActor [weak self] in
                self?.networkAvailabilityChanged(available)
            }
        }
        networkMonitor.start(queue: networkMonitorQueue)

        discovery.onDevicesUpdated = {
            [weak self] discoveredDevices in

            guard let self else { return }

            let movedDeviceIDs =
                self.deviceStore.refreshKnownDevices(
                    from: discoveredDevices,
                    protectedIDs: Set(
                        self.deviceStore.devices.filter {
                            self.hasConnectedBefore($0.id) || self.expectedIdentity(for: $0) != nil
                        }.map(\.id)
                    )
                )

            guard let currentID =
                    self.currentDevice?.id,
                  movedDeviceIDs.contains(
                      currentID
                  ) else {
                return
            }

            self.refreshSelection()
        }
    }

    var currentDevice: TVDevice? {
        transientSelectedDevice ??
            deviceStore.selectedDevice
    }

    /// The TV's last successful connection, for the relative
    /// "last connected" label (nil when never connected).
    func lastConnectedDate(for deviceID: String) -> Date? {
        lastConnectedDates[deviceID]
    }

    /// The other saved TVs, the last used one first.
    var otherSavedTVs: [TVDevice] {
        deviceStore.availableDevices
            .filter { $0.id != currentDevice?.id }
            .enumerated()
            .sorted { first, second in
                let firstDate = lastConnectedDates[first.element.id] ?? .distantPast
                let secondDate = lastConnectedDates[second.element.id] ?? .distantPast

                return firstDate == secondDate
                    ? first.offset < second.offset
                    : firstDate > secondDate
            }
            .map(\.element)
    }

    /// Names the TV a reconnect tap will reach.
    var reconnectButtonTitle: String {
        currentDevice.map { "Reconnect to \($0.name)" } ?? "Reconnect"
    }

    /// Stamps a successful connection. Internal so tests can drive it.
    func markConnected(_ deviceID: String, at date: Date = .now) {
        lastConnectedDates[deviceID] = date
        persistLastConnectedDates()
    }

    /// A TV Orbit has reached is held to its own identity, so another
    /// device at the same address can't take its place.
    func hasConnectedBefore(_ deviceID: String) -> Bool {
        lastConnectedDates[deviceID] != nil || olderPairedIDs.contains(deviceID)
    }

    /// Said once: after the first connection the user knows what works.
    func needsBetaNotice(_ device: TVDevice) -> Bool {
        device.platform.isBeta && !hasConnectedBefore(device.id)
    }

    private func forgetConnectionHistory(of deviceID: String) {
        lastConnectedDates[deviceID] = nil

        guard olderPairedIDs.contains(deviceID) else { return }

        olderPairedIDs.removeAll { $0 == deviceID }
        UserDefaults.standard.set(
            olderPairedIDs,
            forKey: AppSettings.Keys.pairedHistoryIDs
        )
    }

    private func persistLastConnectedDates() {
        // An unreadable list looks empty. Pruning against it would lose
        // the dates of TVs that may still be recovered.
        if !deviceStore.hasUnreadableSavedDevices {
            let savedIDs = Set(deviceStore.devices.map(\.id))
            lastConnectedDates = lastConnectedDates.filter {
                savedIDs.contains($0.key)
            }
        }

        UserDefaults.standard.set(
            lastConnectedDates.mapValues { $0.timeIntervalSince1970 },
            forKey: AppSettings.Keys.lastConnectedAt
        )
    }

    /// An explicit request to connect (Reconnect, Retry, choosing a TV).
    /// It is the only thing that may wake a sleeping TV or try again
    /// after the TV turned Orbit away.
    func connectFromUserAction() {
        requestedWakeDeviceID = nil
        if let device = currentDevice, connectionState == .unavailable || connectionState == .off,
           hasConnectedBefore(device.id), expectedIdentity(for: device) == device.id,
           !device.wakeAddresses.isEmpty {
            requestedWakeDeviceID = device.id
        }
        repairRequiredDeviceID = nil
        connectionProblem = nil
        if let id = currentDevice?.id { lastRecovery.removeValue(forKey: id) }
        connect()
    }

    var requiresPairing: Bool {
        if case .none = pairingRequirement {
            return false
        }
        return true
    }

    var shouldShowTVApprovalHint: Bool {
        guard connectionState == .connecting,
              let device = currentDevice else {
            return false
        }

        if approvalPromptDeviceID == device.id { return true }

        switch device.platform {
        case .samsung:
            return !SamsungTizenAdapter
                .hasStoredCredential(for: device)
        case .lgWebOS:
            return !LGWebOSAdapter
                .hasStoredCredential(for: device)
        default:
            return false
        }
    }

    var pendingProCandidateName: String? {
        pendingProCandidate?.name
    }

    var canReplaceFreeTVWithPendingCandidate: Bool {
        !purchases.isPremium &&
        pendingProCandidate != nil &&
        UserDefaults.standard.string(
            forKey: AppSettings.Keys.freeDeviceID
        ) != nil
    }

    var connectionMessage: String? {
        switch connectionState {
        case .connecting:
            switch currentDevice?.platform {
            case .samsung, .lgWebOS:
                if shouldShowTVApprovalHint {
                    return "Look at your TV and choose Allow with your TV remote."
                }
                return "Connecting to your TV…"
            case .androidTV:
                if requiresPairing {
                    return "Enter the code shown on your TV."
                }
                return "Connecting to Google TV…"
            case .vizio:
                return requiresPairing ? "Enter the 4-digit code shown on your Vizio TV." : "Connecting to Vizio TV…"
            case .fireTV:
                if requiresPairing {
                    return "Enter the 4-digit code shown on your Fire TV."
                }
                return "Connecting to Fire TV…"
            default:
                return nil
            }

        case .unavailable:
            return lastControlError

        case .connected, .off:
            return nil
        }
    }

    @discardableResult
    func prepareSelection(
        _ device: TVDevice
    ) async -> Bool {
        // A background reconnect starts a new session, but must not discard
        // the TV being chosen here. Only a newer choice may.
        selectionRequest += 1
        let request = selectionRequest
        if let saved = deviceStore.devices.first(where: {
            expectedIdentity(for: $0) != nil && deviceStore.matchesStoredDevice(device, id: $0.id)
        }), saved.host != device.host,
           let expected = expectedIdentity(for: saved) {
            let identified = await identifySaved(device, expected)
            guard !Task.isCancelled, isForeground, selectionRequest == request else { return false }
            if let identified {
                deviceStore.updateVerifiedEndpoint(savedID: saved.id, candidate: identified)
            }
            return select(deviceStore.devices.first(where: { $0.id == saved.id }) ?? saved)
        }

        if purchases.isPremium {
            return select(device)
        }

        guard let freeID = settledFreeID else {
            return select(device)
        }

        if deviceStore.matchesStoredDevice(
            device,
            id: freeID
        ) {
            return select(device)
        }

        let identified = await identifyNew(device)
        guard !Task.isCancelled, isForeground, selectionRequest == request else { return false }
        if let identified {
            guard identified.id == freeID ||
                    deviceStore.matchesStoredDevice(
                        identified,
                        id: freeID
                    ) else {
                pendingProCandidate = identified
                return false
            }

            if identified.id == freeID {
                deviceStore.updateVerifiedEndpoint(savedID: freeID, candidate: identified)
                if let saved = deviceStore.devices.first(where: { $0.id == freeID }) {
                    return select(saved)
                }
            }
            return select(identified)
        }

        // Android TV can identify itself from the remote TLS server key
        // during connection. Other unresolved candidates fall back to
        // the staged verification in select(_:).
        return select(device)
    }

    @discardableResult
    func select(_ candidate: TVDevice) -> Bool {
        selectionRequest += 1
        requestedWakeDeviceID = nil
        // A matching discovery alias is useful for selection, not proof
        // that the candidate's endpoint belongs to a saved paired TV.
        let device: TVDevice
        if let saved = deviceStore.devices.first(where: {
            expectedIdentity(for: $0) != nil &&
                deviceStore.matchesStoredDevice(candidate, id: $0.id)
        }) {
            device = saved
        } else {
            device = candidate
        }
        pendingFreeVerification = nil
        pendingProCandidate = nil
        reconnectAttempt = 0
        connectionProblem = nil

        let freeID = settledFreeID
        let requiresFreeVerification =
            !purchases.isPremium &&
            freeID != nil &&
            !deviceStore.matchesStoredDevice(
                device,
                id: freeID!
            )

        if requiresFreeVerification,
           let freeID {
            // Keep an unverified candidate entirely in memory. It must not
            // become a saved/selected TV until its durable identity proves
            // that it is the user's Free TV.
            pendingFreeVerification = (
                freeDeviceID: freeID,
                candidateDeviceID: device.id
            )
            transientSelectedDevice = device
        } else {
            transientSelectedDevice = nil
        }

        connectTask?.cancel()
        reconnectTask?.cancel()
        eventTask?.cancel()
        connectingDeviceID = nil
        invalidateSession()

        let previousAdapter = adapter
        let selectedDevice: TVDevice

        if requiresFreeVerification {
            selectedDevice = device
        } else {
            selectedDevice =
                deviceStore.addOrUpdate(device)

            if purchases.isPremium ||
                freeID == nil {
                UserDefaults.standard.set(
                    selectedDevice.id,
                    forKey: AppSettings.Keys.freeDeviceID
                )
            }
        }

        let replacement =
            makeSessionAdapter(for: selectedDevice)
        adapter = replacement
        connectionState = .connecting
        currentCapabilities =
            selectedDevice.capabilities
        pairingRequirement = .none
        lastControlError = nil

        if let previousAdapter { enqueueDisconnect(previousAdapter) }
        let barrier = backgroundDisconnect
        let epoch = sessionEpoch
        Task { @MainActor [weak self, replacement] in
            await barrier?.value

            guard let self, self.sessionEpoch == epoch,
                  self.adapter === replacement else {
                return
            }

            self.connect()
        }

        return true
    }

    private func finalizeResolvedDevice(
        originalDeviceID: String,
        resolvedDevice: TVDevice,
        adapter: TVControlling
    ) async -> Bool {
        guard let pending =
                pendingFreeVerification,
              pending.candidateDeviceID ==
                originalDeviceID else {
            transientSelectedDevice = nil
            deviceStore.reconcile(
                oldDeviceID: originalDeviceID,
                with: resolvedDevice
            )
            favorites.migrate(
                from: originalDeviceID,
                to: resolvedDevice.id
            )
            return true
        }

        pendingFreeVerification = nil

        // Pro arrived while the TV was still being checked. It's a TV like
        // any other now.
        if purchases.isPremium {
            transientSelectedDevice = nil
            let saved = deviceStore.addOrUpdate(resolvedDevice)
            deviceStore.select(saved)
            favorites.migrate(from: originalDeviceID, to: saved.id)
            UserDefaults.standard.set(saved.id, forKey: AppSettings.Keys.freeDeviceID)
            return true
        }

        let isFreeTV =
            resolvedDevice.id ==
                pending.freeDeviceID ||
            deviceStore.matchesStoredDevice(
                resolvedDevice,
                id: pending.freeDeviceID
            )

        if isFreeTV {
            transientSelectedDevice = nil
            deviceStore.reconcile(
                oldDeviceID:
                    pending.freeDeviceID,
                with: resolvedDevice
            )
            favorites.migrate(
                from: pending.freeDeviceID,
                to: resolvedDevice.id
            )

            if let accepted =
                deviceStore.devices.first(
                    where: {
                        $0.id ==
                            resolvedDevice.id
                    }
                ) {
                deviceStore.select(accepted)
            }

            UserDefaults.standard.set(
                resolvedDevice.id,
                forKey:
                    AppSettings.Keys.freeDeviceID
            )
            return true
        }

        // Verification rejected the candidate. Because it was never written
        // to DeviceStore, restoring the Free TV is transactional and cannot
        // delete a previously saved Pro TV or its pairing credential.
        // Keep the resolved candidate briefly so a successful Pro purchase
        // can resume the user's original action without making them find it again.
        pendingProCandidate = resolvedDevice
        transientSelectedDevice = nil
        let epoch = sessionEpoch
        await adapter.disconnect()
        guard ownsSession(adapter, epoch: epoch) else { return false }

        if let freeDevice =
            deviceStore.devices.first(
                where: {
                    $0.id ==
                        pending.freeDeviceID
                }
            ) {
            deviceStore.select(freeDevice)
        }

        pairingRequirement = .none
        connectionState = .connecting
        currentCapabilities =
            currentDevice?.capabilities ?? []
        lastControlError = nil
        proGateRequested = true
        refreshSelection()
        return false
    }

    private func abandonPendingFreeVerification() {
        guard let pending =
                pendingFreeVerification else {
            return
        }

        pendingFreeVerification = nil
        transientSelectedDevice = nil

        if let freeDevice =
            deviceStore.devices.first(
                where: {
                    $0.id ==
                        pending.freeDeviceID
                }
            ) {
            deviceStore.select(freeDevice)
        }
    }

    private func entitlementsChanged() {
        enforceFreeSelectionIfNeeded()
        // A connection left open for a Watch or widget ends with Pro, too.
        guard !purchases.isPremium else { return }
        for device in deviceStore.devices where !canUse(device) {
            Task { await shortcutSession.close(for: device.id) }
        }
    }

    /// Without a Free TV on record, every saved TV would count as the one.
    private func chooseFreeTVIfMissing() {
        guard !deviceStore.hasUnreadableSavedDevices, let selected = deviceStore.selectedDeviceID else { return }
        let freeID = UserDefaults.standard.string(forKey: AppSettings.Keys.freeDeviceID)
        guard !deviceStore.devices.contains(where: { $0.id == freeID }) else { return }
        UserDefaults.standard.set(selected, forKey: AppSettings.Keys.freeDeviceID)
    }

    private func enforceFreeSelectionIfNeeded() {
        if purchases.entitlementsResolved, !purchases.isPremium { chooseFreeTVIfMissing() }
        guard purchases.entitlementsResolved,
              !purchases.isPremium,
              pendingFreeVerification == nil,
              transientSelectedDevice == nil,
              let freeID = UserDefaults.standard.string(
                  forKey: AppSettings.Keys.freeDeviceID
              ),
              let freeDevice = deviceStore.devices.first(
                  where: { $0.id == freeID }
              ),
              deviceStore.selectedDeviceID != freeID else {
            return
        }

        deviceStore.select(freeDevice)
        refreshSelection()
    }

    func dismissProGate() {
        proGateRequested = false
        clearPendingProSelection()
    }

    func clearPendingProSelection() {
        if !purchases.isPremium {
            pendingProCandidate = nil
        }
    }

    func resumePendingProSelection() {
        guard purchases.isPremium,
              let candidate = pendingProCandidate else {
            return
        }

        pendingProCandidate = nil
        _ = select(candidate)
    }

    @discardableResult
    func replaceFreeTVWithPendingCandidate() -> Bool {
        guard !purchases.isPremium,
              let candidate = pendingProCandidate else {
            return false
        }

        if let freeID = UserDefaults.standard.string(
            forKey: AppSettings.Keys.freeDeviceID
        ),
        let freeDevice = deviceStore.devices.first(
            where: { $0.id == freeID }
        ) {
            favorites.removeAll(for: freeDevice.id)
            deviceStore.remove(freeDevice)
        }

        UserDefaults.standard.removeObject(
            forKey: AppSettings.Keys.freeDeviceID
        )

        pendingFreeVerification = nil
        transientSelectedDevice = nil
        pendingProCandidate = nil
        proGateRequested = false

        return select(candidate)
    }

    /// The Free TV, once it has worked. Until then another TV may take its
    /// place: a wrong pick, or a TV Orbit can't control, must not put the
    /// first working remote behind Pro.
    private var settledFreeID: String? {
        guard let freeID = UserDefaults.standard.string(forKey: AppSettings.Keys.freeDeviceID) else { return nil }
        guard let saved = deviceStore.devices.first(where: { $0.id == freeID }) else { return freeID }
        return hasConnectedBefore(freeID) || expectedIdentity(for: saved) != nil ? freeID : nil
    }

    /// Whether choosing this TV works without Pro.
    func canChoose(_ device: TVDevice) -> Bool {
        canUse(device) || settledFreeID == nil
    }

    func canUse(_ device: TVDevice) -> Bool {
        if purchases.isPremium {
            return true
        }

        let freeID = UserDefaults.standard.string(forKey: AppSettings.Keys.freeDeviceID)
        return freeID == nil || freeID == device.id
    }

    /// The one TV that works with or without Pro.
    private func isFreeTV(_ device: TVDevice) -> Bool {
        UserDefaults.standard.string(forKey: AppSettings.Keys.freeDeviceID) == device.id
    }

    @discardableResult
    func activate(_ device: TVDevice) -> Bool {
        guard canChoose(device) else {
            pendingProCandidate = device
            return false
        }

        if purchases.isPremium || settledFreeID == nil {
            UserDefaults.standard.set(device.id, forKey: AppSettings.Keys.freeDeviceID)
        }

        selectionRequest += 1
        requestedWakeDeviceID = nil
        repairRequiredDeviceID = nil
        lastRecovery.removeValue(forKey: device.id)
        deviceStore.select(device)
        refreshSelection()
        return true
    }

    private func expectedIdentity(for device: TVDevice) -> String? {
        guard let identity = TVReconnectIdentity.expectedID(for: device) else { return nil }
        if device.platform == .androidTV || hasConnectedBefore(device.id) {
            return identity
        }
        switch device.platform {
        case .samsung where SamsungTizenAdapter.hasStoredCredential(for: device): return identity
        case .lgWebOS where LGWebOSAdapter.hasStoredCredential(for: device): return identity
        default: return nil
        }
    }

    private func makeSessionAdapter(for device: TVDevice) -> TVControlling {
        makeAdapter(device, expectedIdentity(for: device))
    }

    func connect() {
        guard isForeground, pairingAttempt == nil else { return }
        // A shortcut can start the app without its screen. The remote connects
        // when the user opens it, not then.
        guard UIApplication.shared.applicationState != .background else { return }
        if let id = currentDevice?.id, repairRequiredDeviceID == id { return }
        guard networkAvailable != false else {
            requestedWakeDeviceID = nil
            if currentDevice != nil {
                connectionState = .unavailable
                lastControlError = TVConnectionProblem.noNetworkMessage
            }
            return
        }
        // The App Store can take its time. The Free TV doesn't wait for it.
        guard purchases.entitlementsResolved || currentDevice.map(isFreeTV) == true else {
            entitlementTask?.cancel()
            entitlementTask = Task { @MainActor [weak self] in
                guard let self else { return }

                await self.purchases.refreshEntitlements()

                guard !Task.isCancelled else {
                    return
                }

                self.entitlementTask = nil
                self.enforceFreeSelectionIfNeeded()
                self.connect()
            }
            return
        }

        guard let device = currentDevice else {
            adapter = nil
            connectionState = .connecting
            currentCapabilities = []
            pairingRequirement = .none
            return
        }

        if connectingDeviceID == device.id,
           connectionState == .connecting {
            return
        }

        connectTask?.cancel()
        reconnectTask?.cancel()
        reconnectTask = nil
        eventTask?.cancel()
        invalidateSession()

        if adapter?.device.id != device.id || expectedIdentity(for: device) != nil {
            let previousAdapter = adapter
            let replacement = makeSessionAdapter(for: device)
            adapter = replacement

            if let previousAdapter {
                enqueueDisconnect(previousAdapter)
            }
        }

        guard let adapter else { return }

        // The remote takes over from a connection a Watch or widget left open.
        if shortcutSession.isIdle {
            let previous = backgroundDisconnect
            backgroundDisconnect = Task { [shortcutSession] in
                await previous?.value
                await shortcutSession.close()
            }
        }

        let deviceID = device.id
        let epoch = sessionEpoch
        let disconnectBarrier = backgroundDisconnect
        connectingDeviceID = deviceID
        connectionState = .connecting
        lastControlError = nil

        if let lg = adapter as? LGWebOSAdapter {
            lg.onApprovalPrompt = { [weak self, weak lg] in
                guard let self, let lg, self.ownsSession(lg, epoch: epoch) else { return }
                self.approvalPromptDeviceID = deviceID
            }
        }

        log.add(.connecting, at: Self.uptime)
        connectionReport = TVConnectionReport(platform: device.platform, at: Self.uptime)
        adapter.onStage = { [weak self, weak adapter] stage in
            // An attempt that was given up has nothing more to tell.
            guard let self, let adapter, self.ownsSession(adapter, epoch: epoch) else { return }
            self.connectionReport?.reach(stage, at: Self.uptime)
        }
        connectTask = Task { @MainActor [weak self, adapter] in
            do {
                await disconnectBarrier?.value
                let started = Self.uptime
                guard let self, self.ownsSession(adapter, epoch: epoch) else { return }
                // Subscribe before opening the socket: a disconnect between
                // connect completion and final identity persistence must not vanish.
                let events = adapter.events
                let connection = try await adapter.connect()

                guard self.ownsSession(adapter, epoch: epoch),
                      self.currentDevice?.id == deviceID else {
                    return
                }

                let resolvedDevice = adapter.device

                // A PIN prompt is not a successful pairing or proof of identity.
                if case .none = connection.pairingRequirement {
                    guard await self.finalizeResolvedDevice(
                        originalDeviceID: deviceID,
                        resolvedDevice: resolvedDevice,
                        adapter: adapter
                    ), self.ownsSession(adapter, epoch: epoch) else { return }

                    if connection.state == .connected {
                        self.recordSuccessfulConnection(resolvedDevice)
                    }
                }
                if case .none = connection.pairingRequirement {
                    self.log.add(.connected(milliseconds: Int((Self.uptime - started) * 1000)), at: Self.uptime)
                    self.connectionReport?.reach(.connected, at: Self.uptime)
                } else {
                    self.connectionReport?.waitForCode(at: Self.uptime)
                    self.log.add(.needsPairing, at: Self.uptime)
                }
                self.requestedWakeDeviceID = nil
                self.reconnectAttempt = 0
                self.reconnectTask?.cancel()
                self.reconnectTask = nil
                self.connectionState = connection.state
                self.connectionProblem = nil
                self.currentCapabilities = connection.capabilities
                self.pairingRequirement = connection.pairingRequirement
                self.lastControlError = nil
                self.connectingDeviceID = nil

                if case .none = connection.pairingRequirement {
                    self.startEventMonitoring(
                        adapter: adapter,
                        deviceID: resolvedDevice.id,
                        stream: events
                    )
                    if connection.state == .connected { self.sendHeldPresses(for: deviceID) }
                }
            } catch {
                // Whatever Orbit cancelled itself ends here.
                guard !Task.isCancelled,
                      let self,
                      self.ownsSession(adapter, epoch: epoch),
                      self.currentDevice?.id == deviceID else {
                    return
                }
                // iOS can cancel an attempt, too, such as when the phone moves
                // to another Wi-Fi. That is a lost connection like any other.
                let error: Error = error is CancellationError ? TVControlError.unreachable : error

                let wasVerifyingFreeTV =
                    self.pendingFreeVerification != nil

                self.abandonPendingFreeVerification()

                if wasVerifyingFreeTV {
                    self.connectingDeviceID = nil
                    self.refreshSelection()
                    return
                }

                var wakeDenied = false
                if self.requestedWakeDeviceID == deviceID {
                    self.requestedWakeDeviceID = nil
                    if self.networkAvailable != false,
                       self.shouldAttemptWake(error: error, device: device) {
                        let result = await self.wake(device.wakeAddresses)
                        guard self.ownsSession(adapter, epoch: epoch),
                              self.currentDevice?.id == deviceID else { return }
                        switch result {
                        case .sent:
                            do { try await Task.sleep(nanoseconds: 1_200_000_000) }
                            catch { return }
                            guard self.ownsSession(adapter, epoch: epoch) else { return }
                            self.connectingDeviceID = nil
                            self.connectionState = .unavailable
                            self.connect()
                            return
                        case .broadcastNotPermitted: wakeDenied = true
                        default: break
                        }
                    }
                }

                if let expected = self.expectedIdentity(for: device),
                   self.deviceStore.devices.contains(where: { $0.id == deviceID }),
                   self.networkAvailable != false,
                   self.shouldSearchForEndpoint(error: error, deviceID: deviceID) {
                    let recovered = await findMoved(device, expected)
                    if self.ownsSession(adapter, epoch: epoch) {
                        self.connectionReport?.search = recovered == nil ? .notFound : .found
                    }
                    if let recovered,
                       self.ownsSession(adapter, epoch: epoch),
                       self.currentDevice?.id == deviceID,
                       self.deviceStore.updateVerifiedEndpoint(savedID: deviceID, candidate: recovered) {
                        self.refreshSelection()
                        return
                    }
                    guard self.ownsSession(adapter, epoch: epoch),
                          self.currentDevice?.id == deviceID else { return }
                }

                self.connectionState = .unavailable
                let problem = self.problem(for: error, deviceID: deviceID)
                self.connectionProblem = problem
                self.log.add(.problem(problem), at: Self.uptime)
                self.connectionReport?.fail(problem)
                self.currentCapabilities =
                    self.currentDevice?.capabilities ??
                    self.currentCapabilities
                self.pairingRequirement = .none
                self.lastControlError = wakeDenied
                    ? "Turn on your TV with its physical remote. Orbit will reconnect when it becomes reachable."
                    : self.userFacingMessage(for: error)
                self.connectingDeviceID = nil

                let shouldRetry: Bool

                if let controlError = error as? TVControlError {
                    switch controlError {
                    case .unreachable, .transport, .otherDevice:
                        shouldRetry = true

                    case .rejected(let status, _):
                        shouldRetry = status.map { $0 >= 500 } ?? false

                    case .permissionDenied:
                        self.repairRequiredDeviceID = deviceID
                        shouldRetry = false
                    case .invalidResponse:
                        // A recycled address may answer with the wrong
                        // protocol. Treat it as transient for a known TV.
                        shouldRetry = self.expectedIdentity(for: device) != nil
                    case .unsupported:
                        shouldRetry = false
                    }
                } else {
                    shouldRetry = true
                }

                if shouldRetry {
                    self.scheduleReconnect(
                        adapter: adapter,
                        deviceID: deviceID
                    )
                }
                if !wakeDenied { await self.lookCloser(at: device, after: error, problem: problem, epoch: epoch) }
            }
        }
    }

    /// Finds out more about a TV that can't be reached. The first tries tell
    /// everything there is to learn, so later ones don't ask again.
    private func lookCloser(
        at device: TVDevice, after error: Error, problem: TVConnectionProblem, epoch: Int
    ) async {
        guard problem == .unreachable || problem == .asleep, reconnectAttempt <= 3,
              let port = Self.servicePort(of: device) else { return }
        let refined = problem.refined(by: await checkAddress(device.host, port))
        // While iOS asks about Local Network, Orbit isn't active and "denied"
        // isn't an answer yet.
        guard refined != problem, ownsSession(epoch: epoch), connectionState == .unavailable,
              UIApplication.shared.applicationState == .active else { return }
        connectionProblem = refined
        log.add(.problem(refined), at: Self.uptime)
        connectionReport?.fail(refined)
        // An adapter that knows its TV already said more than "not ready".
        if refined == .notReady, case .transport = error as? TVControlError { return }
        if let message = refined.message { lastControlError = message }
    }

    private static func servicePort(of device: TVDevice) -> UInt16? {
        let usual: Int? = switch device.platform {
        case .samsung: 8002
        case .lgWebOS: 3001
        case .androidTV: 6466
        default: device.port
        }
        return usual.flatMap(UInt16.init(exactly:))
    }

    func appDidBecomeActive() {
        if !isForeground { log.add(.backInOrbit, at: Self.uptime) }
        isForeground = true

        Task { @MainActor [weak self] in
            guard let self else { return }

            await self.purchases.refreshForForeground()
            self.enforceFreeSelectionIfNeeded()
        }

        guard currentDevice != nil else {
            wasBackgrounded = false
            return
        }

        let shouldReconnect =
            networkAvailable != false &&
            repairRequiredDeviceID != currentDevice?.id &&
            (wasBackgrounded ||
            connectionState == .connecting ||
            connectionState == .unavailable)

        let returningFromBackground =
            wasBackgrounded
        wasBackgrounded = false

        if requiresPairing,
           returningFromBackground,
           let adapter {
            let epoch = sessionEpoch
            let disconnectBarrier = backgroundDisconnect
            Task { @MainActor [weak self, adapter] in
                do {
                    await disconnectBarrier?.value
                    guard let self, self.ownsSession(adapter, epoch: epoch) else { return }
                    let requirement =
                        try await adapter
                            .pairingRequirement()

                    guard self.ownsSession(adapter, epoch: epoch) else { return }

                    self.pairingRequirement =
                        requirement
                    self.connectionState =
                        .connecting
                    self.lastControlError = nil
                } catch {
                    guard let self,
                          self.ownsSession(adapter, epoch: epoch) else {
                        return
                    }

                    self.lastControlError =
                        self.userFacingMessage(for: error)
                }
            }
            return
        }

        if !requiresPairing,
           shouldReconnect {
            reconnectAttempt = 0
            connect()
        }
    }

    func appDidEnterBackground() {
        log.add(.leftOrbit, at: Self.uptime)
        requestedWakeDeviceID = nil
        heldPresses.clear()
        isForeground = false
        wasBackgrounded = true
        reconnectAttempt = 0
        entitlementTask?.cancel()
        entitlementTask = nil
        connectTask?.cancel()
        connectTask = nil
        reconnectTask?.cancel()
        reconnectTask = nil
        eventTask?.cancel()
        eventTask = nil
        connectingDeviceID = nil
        invalidateSession()

        guard let activeAdapter = adapter else {
            return
        }

        if networkAvailable != false, repairRequiredDeviceID != currentDevice?.id {
            connectionState = .connecting
        }

        // Saying goodbye can include letting go of a held button. Without this,
        // iOS may stop the app before that leaves the phone.
        let background = BackgroundTime()
        let previous = backgroundDisconnect
        backgroundDisconnect = Task {
            await previous?.value
            await activeAdapter.disconnect()
            background.end()
        }
    }

    private func recordSuccessfulConnection(_ device: TVDevice) {
        let isNew = !hasConnectedBefore(device.id)
        markConnected(device.id)
        applyImportedSettings(to: device, isNew: isNew)
        lastRecovery.removeValue(forKey: device.id)
        LastReachedTVStore.save(device)
        discovery.refreshLastReachedRecord()
    }

    @discardableResult
    func submitPairing(
        _ response: TVPairingResponse
    ) async -> Bool {
        guard let adapter, let currentDevice,
              isForeground, requiresPairing, pairingAttempt == nil else { return false }
        let epoch = sessionEpoch
        let attempt = UUID()
        pairingAttempt = attempt
        defer { if pairingAttempt == attempt { pairingAttempt = nil } }
        lastControlError = nil

        do {
            await backgroundDisconnect?.value
            guard ownsSession(adapter, epoch: epoch) else { return false }
            let events = adapter.events
            try await adapter.pair(using: response)
            guard ownsSession(adapter, epoch: epoch), pairingAttempt == attempt else { return false }

            let resolvedDevice = adapter.device

            let accepted =
                await finalizeResolvedDevice(
                    originalDeviceID:
                        currentDevice.id,
                    resolvedDevice: resolvedDevice,
                    adapter: adapter
                )

            if !accepted {
                return true
            }
            guard ownsSession(adapter, epoch: epoch), pairingAttempt == attempt else { return false }
            recordSuccessfulConnection(resolvedDevice)
            log.add(.paired, at: Self.uptime)
            connectionReport?.reach(.connected, at: Self.uptime)

            pairingRequirement = .none
            currentCapabilities = resolvedDevice.capabilities
            connectionState = .connected
            lastControlError = nil

            startEventMonitoring(
                adapter: adapter,
                deviceID: resolvedDevice.id,
                stream: events
            )
            return true
        } catch {
            guard ownsSession(adapter, epoch: epoch), pairingAttempt == attempt else { return false }
            log.add(.pairingFailed, at: Self.uptime)
            lastControlError = userFacingMessage(for: error)
            return false
        }
    }

    /// Asks the TV for a fresh code. A rejected code ends the TV's
    /// pairing session, so typing another one into it can never work.
    func restartPairing() async -> Bool {
        guard isForeground, requiresPairing, let adapter else { return false }

        let epoch = sessionEpoch
        lastControlError = nil

        do {
            let requirement = try await adapter.pairingRequirement()

            guard ownsSession(adapter, epoch: epoch), requiresPairing else {
                return false
            }

            pairingRequirement = requirement
            return true
        } catch {
            guard ownsSession(adapter, epoch: epoch) else { return false }

            lastControlError = userFacingMessage(for: error)
            return false
        }
    }

    func cancelPairing() {
        guard requiresPairing else { return }

        let activeAdapter = adapter
        invalidateSession()
        connectTask?.cancel()
        connectTask = nil
        connectingDeviceID = nil
        adapter = nil
        let wasVerifyingFreeTV =
            pendingFreeVerification != nil

        abandonPendingFreeVerification()

        if wasVerifyingFreeTV {
            pairingRequirement = .none
            if let activeAdapter { enqueueDisconnect(activeAdapter) }
            refreshSelection()
            return
        }

        pairingRequirement = .none
        connectionState = .unavailable
        lastControlError =
            "Pairing canceled. Reconnect when you’re ready."

        if let activeAdapter { enqueueDisconnect(activeAdapter) }
    }

    var supportsNativeRemoteHold: Bool {
        guard connectionState == .connected, !requiresPairing else { return false }
        return currentCapabilities.contains(.nativePressRelease)
    }

    func nativeHold(_ command: RemoteCommand, token: UUID, pressed: Bool) {
        if pressed {
            guard isForeground, supportsNativeRemoteHold, let adapter,
                  !nativeHoldGestures.values.contains(command),
                  nativeHoldGestures[token] == nil else { return }
            let epoch = sessionEpoch
            nativeHoldGestures[token] = command
            // The token is used once, so this does nothing after a release.
            Task { [weak self, holdLimit] in
                try? await Task.sleep(for: .seconds(holdLimit))
                self?.nativeHold(command, token: token, pressed: false)
            }
            commandQueue.enqueue(
                command: command, coalescing: false
            ) { [weak self, adapter] in
                guard let self, self.ownsSession(adapter, epoch: epoch),
                      self.nativeHoldGestures[token] == command else { return }
                do {
                    try await adapter.beginPress(command)
                } catch {
                    guard self.ownsSession(adapter, epoch: epoch) else { return }
                    // A write might have reached the TV even if it failed locally.
                    try? await adapter.endPress(command)
                    self.nativeHoldGestures.removeValue(forKey: token)
                    self.applyControlError(error)
                }
            }
        } else {
            guard nativeHoldGestures.removeValue(forKey: token) == command,
                  let adapter else { return }
            let epoch = sessionEpoch
            commandQueue.enqueue(command: command, coalescing: false, isRelease: true) { [weak self, adapter] in
                guard let self, self.ownsSession(adapter, epoch: epoch) else { return }
                // Release isn't gated by connectionState, because the TV
                // could have received Press immediately before a drop.
                do {
                    try await adapter.endPress(command)
                    self.deliveredPresses += 1
                    if command.changesReadableState { self.readStateSoon(from: adapter, epoch: epoch) }
                } catch {
                    guard self.ownsSession(adapter, epoch: epoch) else { return }
                    self.applyControlError(error)
                }
            }
        }
    }

    func releaseAllNativeHolds() {
        for (token, command) in Array(nativeHoldGestures) {
            nativeHold(command, token: token, pressed: false)
        }
    }

    /// Returns whether the press was taken, so the control can confirm it.
    @discardableResult
    func send(
        _ command: RemoteCommand,
        isRepeat: Bool = false
    ) -> Bool {
        guard isForeground else { return false }

        guard !requiresPairing else { return false }

        // This also keeps a held button from restarting a failed connection
        // eight times a second.
        if isRepeat {
            guard pressEpoch == sessionEpoch else { return false }
        } else {
            pressEpoch = sessionEpoch
        }

        if connectionState == .connecting {
            return !isRepeat && takesPressesWhileReconnecting && holdUntilConnected(command)
        }

        if connectionState == .unavailable {
            if !isRepeat, takesPressesWhileReconnecting { holdUntilConnected(command) }
            reconnectAttempt = 0
            connect()
            return true
        }

        guard let adapter else { return false }
        let epoch = sessionEpoch

        let accepted = commandQueue.enqueue(
            command: command,
            coalescing: isRepeat
        ) { [weak self, adapter] in
            guard let self,
                  self.ownsSession(adapter, epoch: epoch) else {
                return
            }

            do {
                try await self.deliver(command, with: adapter, epoch: epoch)
            } catch is CancellationError {
                return
            } catch {
                guard self.ownsSession(adapter, epoch: epoch) else {
                    return
                }

                self.commandFailed(command, error)
            }
        }

        return accepted
    }

    private func deliver(_ command: RemoteCommand, with adapter: TVControlling, epoch: Int) async throws {
        commandInFlightCount += 1
        defer { commandInFlightCount -= 1 }
        let start = Self.uptime
        try await adapter.send(command)
        guard ownsSession(adapter, epoch: epoch) else { throw CancellationError() }

        known.sent(command, delivery: adapter.delivery, took: Self.uptime - start, at: Self.uptime)
        log.sent(took: Self.uptime - start)
        deliveredPresses += 1
        commandSucceeded()
        // Turning on or off takes a TV longer than changing its volume.
        if command.changesReadableState {
            readStateSoon(from: adapter, epoch: epoch, after: command == .power ? 2.5 : 0.6)
        }
    }

    /// A TV that took a command can still be on standby.
    private func commandSucceeded() {
        lastControlError = nil
        lastFailedCommand = nil
        connectionState = liveTVState.powerState ?? .connected
    }

    private func commandFailed(_ command: RemoteCommand, _ error: Error) {
        // The TV may have taken a Power press whose answer got lost. Offering
        // to press it again could turn the TV back off.
        let mayHaveArrived = (error as? TVControlError)?.affectsConnectionState ?? true
        lastFailedCommand = command == .power && mayHaveArrived ? nil : command
        applyControlError(error)
    }

    static var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// Asks after quick presses have ended and the TV had time to act, and now
    /// and then after that. TVs that report changes by themselves have no
    /// answer to give here, and are left alone.
    private func readStateSoon(from adapter: TVControlling, epoch: Int, after delay: TimeInterval = 0.6) {
        stateTask?.cancel()
        stateTask = Task { @MainActor [weak self, weak adapter] in
            var wait = delay
            while true {
                try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                guard !Task.isCancelled, let source = adapter else { return }
                let askedAt = Self.uptime
                let state = await source.readState()
                // A newer press makes this answer old.
                guard !Task.isCancelled, let self, self.ownsSession(source, epoch: epoch),
                      self.connectionState == .connected || self.connectionState == .off else { return }
                if let state {
                    self.known.answered(state, askedAt: askedAt, at: Self.uptime)
                    if let power = state.powerState, power != self.connectionState { self.connectionState = power }
                } else {
                    self.known.forgetOldAnswers(at: Self.uptime)
                    guard self.known.hasAnswers else { return }
                }
                wait = self.stateInterval
            }
        }
    }

    /// Whether a press is worth taking while Orbit reconnects: only in the
    /// first moments, to a TV that has worked before.
    var takesPressesWhileReconnecting: Bool {
        guard isForeground, !requiresPairing, networkAvailable != false, reconnectAttempt <= 1,
              let deviceID = currentDevice?.id, repairRequiredDeviceID != deviceID,
              lastConnectedDates[deviceID] != nil else { return false }
        return connectionState == .connecting || isBrieflyLost
    }

    /// The connection just dropped and Orbit's first try to restore it is
    /// about to start. Not worth explaining or moving the remote for.
    var isBrieflyLost: Bool {
        connectionState == .unavailable && reconnectTask != nil && reconnectAttempt <= 1
    }

    // MARK: Shortcuts

    /// The apps or inputs that can be picked in Shortcuts, for every saved TV.
    func shortcutTargets(_ kind: RemoteFavoriteKind) -> [(id: String, name: String, tv: String)] {
        let saved = TVShortcutTargets.all()
        return deviceStore.availableDevices.flatMap { device in
            (saved[device.id] ?? []).filter { $0.kind == kind }.map {
                (TVTargetID(deviceID: device.id, targetID: $0.targetID).text, $0.name, device.shortcutName)
            }
        }
    }

    /// How long a shortcut may wait its turn. Siri has given up by then, so
    /// the press would surprise everyone.
    static let shortcutLifetime: TimeInterval = 25

    /// Does one thing on a saved TV for Siri, Shortcuts or the Action button.
    /// Never pairs: a prompt on the TV with nobody looking helps no one.
    /// `lifetime` is for presses nobody waits for: a tap on the Watch or a
    /// widget is worth nothing once it is late.
    func runShortcut(
        _ action: TVShortcutAction, deviceID: String? = nil, lifetime: TimeInterval = AppModel.shortcutLifetime
    ) async throws {
        let deadline = Self.uptime + lifetime
        // Connecting may take a little longer, but not without end.
        let latest = deadline + 6
        guard let device = deviceID.map({ id in deviceStore.availableDevices.first { $0.id == id } })
                ?? deviceStore.availableDevices.first(where: { $0.id == deviceStore.selectedDeviceID }) else {
            throw TVShortcutError.noTV
        }

        // A basic button on the Free TV needs no answer from the App Store.
        if action.proName != nil || !isFreeTV(device) { await purchases.refreshEntitlements() }
        try checkPro(action, on: device)

        // A second tap on the same app while it opens isn't a second request.
        if action.opensApp, let running = runningShortcut,
           running.action == action, running.deviceID == device.id {
            return try await running.task.value
        }

        // One at a time, so quick presses arrive in order.
        let previous = shortcutTask
        let task = Task { @MainActor in
            _ = await previous?.result
            try Task.checkCancellation()
            if Self.uptime > deadline { throw TVShortcutError.unreachable(device.shortcutName) }
            // Pro can end, or the TV be removed, while this waited its turn.
            guard self.deviceStore.devices.contains(where: { $0.id == device.id }) else { throw TVShortcutError.noTV }
            try self.checkPro(action, on: device)
            if try await self.runShortcutOnOpenRemote(action, device: device) { return }
            // That can wait for the remote to connect, and Pro can end meanwhile.
            try self.checkPro(action, on: device)
            guard self.isPaired(with: device) else { throw TVShortcutError.notPaired(device.shortcutName) }
            try await self.shortcutSession.run(
                action, on: device, latest: latest,
                staysConnected: { UIApplication.shared.applicationState == .background }
            ) { self.makeSessionAdapter(for: device) }
        }
        shortcutTask = task
        let id = UUID()
        runningShortcut = (id, action, device.id, task)
        defer { if runningShortcut?.id == id { runningShortcut = nil } }
        try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    private func checkPro(_ action: TVShortcutAction, on device: TVDevice) throws {
        guard canUse(device) else { throw TVShortcutError.otherTVNeedsPro }
        if let name = action.proName, !purchases.isPremium { throw TVShortcutError.needsPro(name) }
    }

    /// Uses the remote's own connection when Orbit is open and connected.
    private func runShortcutOnOpenRemote(_ action: TVShortcutAction, device: TVDevice) async throws -> Bool {
        guard isForeground, !requiresPairing, currentDevice?.id == device.id else { return false }
        // The remote is about to be connected. A second connection next to it
        // would only be in its way.
        for _ in 0..<30 where connectionState == .connecting && connectTask != nil && !requiresPairing {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        guard currentDevice?.id == device.id, !requiresPairing, let adapter,
              connectionState == .connected || connectionState == .off else { return false }
        guard connectionState == .connected || action.isPower else {
            throw TVShortcutError.tvIsOff(device.shortcutName)
        }
        let epoch = sessionEpoch
        switch action {
        case .press(let command, let times):
            // Waits for each press, so "done" means that it was sent.
            for _ in 0..<(command == .power ? 1 : min(max(times, 1), 20)) {
                do {
                    try await commandQueue.enqueueAndWait { [weak self, adapter] in
                        guard let self, self.ownsSession(adapter, epoch: epoch) else { throw CancellationError() }
                        try await self.deliver(command, with: adapter, epoch: epoch)
                    }
                } catch {
                    if !(error is CancellationError), ownsSession(adapter, epoch: epoch) {
                        commandFailed(command, error)
                    }
                    throw TVShortcutSession.explain(error, name: device.shortcutName)
                }
            }
        case .open(let app):
            guard await launch(app) else { throw TVShortcutError.refused(lastControlError ?? "The TV didn’t open that app.") }
        case .select(let input):
            guard await select(input) else { throw TVShortcutError.refused(lastControlError ?? "The TV didn’t switch.") }
        }
        return true
    }

    private func isPaired(with device: TVDevice) -> Bool {
        switch device.platform {
        case .samsung: SamsungTizenAdapter.hasStoredCredential(for: device)
        case .lgWebOS: LGWebOSAdapter.hasStoredCredential(for: device)
        case .androidTV: AndroidTVAdapter.hasStoredPairing(for: device)
        default: hasConnectedBefore(device.id)
        }
    }

    @discardableResult
    private func holdUntilConnected(_ command: RemoteCommand) -> Bool {
        guard let deviceID = currentDevice?.id else { return false }
        return heldPresses.hold(command, for: deviceID, at: ProcessInfo.processInfo.systemUptime)
    }

    private func sendHeldPresses(for deviceID: String) {
        for command in heldPresses.take(for: deviceID, at: ProcessInfo.processInfo.systemUptime) {
            send(command)
        }
    }

    /// Resends the command that last failed — the error toast's Retry
    /// button. A no-op with nothing pending; when the TV is unreachable
    /// the normal send path reconnects instead of enqueueing, and a
    /// repeat failure re-toasts with the fresh message.
    func retryLastFailedCommand() {
        guard let command = lastFailedCommand else { return }

        send(command)
    }

    func send(text: String) async throws {
        guard let adapter, isForeground, !requiresPairing, connectionState == .connected else { throw TVControlError.unreachable }

        let epoch = sessionEpoch

        do {
            try await commandQueue.enqueueAndWait { [weak self, adapter] in
                guard let self,
                      self.ownsSession(adapter, epoch: epoch) else {
                    throw CancellationError()
                }

                commandInFlightCount += 1
                defer { commandInFlightCount -= 1 }

                try await adapter.send(text: text)

                guard self.ownsSession(adapter, epoch: epoch) else {
                    throw CancellationError()
                }

                self.commandSucceeded()
            }
        } catch {
            if !(error is CancellationError), ownsSession(adapter, epoch: epoch) {
                applyControlError(error)
            }
            throw error
        }
    }

    func apps() async -> [TVApp] {
        guard let adapter, isForeground, !requiresPairing,
              connectionState == .connected, currentCapabilities.contains(.appLaunching) else { return [] }
        let epoch = sessionEpoch
        let result = (try? await adapter.apps()) ?? []
        guard ownsSession(adapter, epoch: epoch) else { return [] }
        TVShortcutTargets.remember(
            result.map { RemoteFavorite(kind: .app, targetID: $0.id, name: $0.name) },
            kind: .app, for: adapter.device.id
        )
        return result
    }

    func inputs() async -> [TVInput] {
        guard let adapter, isForeground, !requiresPairing,
              connectionState == .connected, currentCapabilities.contains(.inputSelection) else { return [] }
        let epoch = sessionEpoch
        let result = (try? await adapter.inputs()) ?? []
        guard ownsSession(adapter, epoch: epoch) else { return [] }
        TVShortcutTargets.remember(
            result.map { RemoteFavorite(kind: .input, targetID: $0.id, name: $0.name) },
            kind: .input, for: adapter.device.id
        )
        return result
    }

    /// How long choosing an app or input may wait behind other commands.
    private static let choiceLifetime: TimeInterval = 6

    @discardableResult
    func launch(_ app: TVApp) async -> Bool {
        guard let adapter, isForeground, !requiresPairing, connectionState == .connected, currentCapabilities.contains(.appLaunching) else { return false }
        // A second tap while the app opens would start it twice on some TVs.
        guard openingApp != app.id else { return false }
        openingApp = app.id
        let epoch = sessionEpoch
        defer { if sessionEpoch == epoch, openingApp == app.id { openingApp = nil } }

        do {
            try await commandQueue.enqueueAndWait(lifetime: Self.choiceLifetime) { [weak self] in
                guard let self, self.ownsSession(adapter, epoch: epoch) else { throw CancellationError() }
                try await adapter.launch(app: app)
            }
            guard ownsSession(adapter, epoch: epoch) else { return false }
            lastControlError = nil
            lastFailedCommand = nil
            try await adapter.confirmLaunch()
            guard ownsSession(adapter, epoch: epoch) else { return false }
            known.estimate(.foregroundApp, at: Self.uptime) { $0.foregroundAppID = app.id }
            commandSucceeded()
            readStateSoon(from: adapter, epoch: epoch, after: 2)
            return true
        } catch is CancellationError {
            return false
        } catch {
            guard ownsSession(adapter, epoch: epoch) else { return false }
            lastFailedCommand = nil
            applyControlError(error)
            return false
        }
    }

    @discardableResult
    func select(_ input: TVInput) async -> Bool {
        guard let adapter, isForeground, !requiresPairing, connectionState == .connected, currentCapabilities.contains(.inputSelection) else { return false }
        let epoch = sessionEpoch

        do {
            try await commandQueue.enqueueAndWait(lifetime: Self.choiceLifetime) { [weak self] in
                guard let self, self.ownsSession(adapter, epoch: epoch) else { throw CancellationError() }
                try await adapter.select(input: input)
            }
            guard ownsSession(adapter, epoch: epoch) else { return false }
            // "Source" only opens the TV's own list.
            if !["source", "KEY_SOURCE"].contains(input.id) {
                known.estimate(.input, at: Self.uptime) { $0.inputID = input.id }
            }
            commandSucceeded()
            readStateSoon(from: adapter, epoch: epoch, after: 1.5)
            return true
        } catch is CancellationError {
            return false
        } catch {
            guard ownsSession(adapter, epoch: epoch) else { return false }
            lastFailedCommand = nil
            applyControlError(error)
            return false
        }
    }

    /// Removes a saved TV with everything Orbit keeps about it. When it
    /// is the one in use, Orbit moves on to the last used other TV.
    func forget(_ device: TVDevice) {
        let nextID = otherSavedTVs.first { $0.id != device.id }?.id
        let isCurrent = currentDevice?.id == device.id

        favorites.removeAll(for: device.id)
        forgetConnectionHistory(of: device.id)
        lastRecovery.removeValue(forKey: device.id)
        Task { await shortcutSession.close(for: device.id) }
        if repairRequiredDeviceID == device.id { repairRequiredDeviceID = nil }

        if let record = discovery.lastReachedRecord,
           record.platformRawValue == device.platform.rawValue,
           record.host.lowercased() == device.host.lowercased() {
            discovery.forgetLastReachedTV()
        }

        guard isCurrent else {
            deviceStore.remove(device)
            persistLastConnectedDates()
            return
        }

        selectionRequest += 1
        requestedWakeDeviceID = nil
        connectTask?.cancel()
        connectTask = nil
        reconnectTask?.cancel()
        reconnectTask = nil
        eventTask?.cancel()
        eventTask = nil
        connectingDeviceID = nil
        invalidateSession()

        let previousAdapter = adapter
        adapter = nil

        transientSelectedDevice = nil
        deviceStore.remove(device, selecting: nextID)
        persistLastConnectedDates()

        if let previousAdapter { enqueueDisconnect(previousAdapter) }
        let epoch = sessionEpoch
        let barrier = backgroundDisconnect
        Task { @MainActor [weak self] in
            await barrier?.value

            guard let self, self.sessionEpoch == epoch else { return }

            if self.currentDevice != nil {
                self.refreshSelection()
            } else {
                self.connectionState = .connecting
                self.currentCapabilities = []
                self.pairingRequirement = .none
                self.lastControlError = nil
            }
        }
    }

    func refreshSelection() {
        connectTask?.cancel()
        connectTask = nil
        reconnectTask?.cancel()
        reconnectTask = nil
        eventTask?.cancel()
        eventTask = nil
        connectingDeviceID = nil
        connectionProblem = nil
        invalidateSession()

        let previousAdapter = adapter
        if previousAdapter?.device.id != currentDevice?.id { log.add(.otherTV, at: Self.uptime) }
        let replacement = currentDevice.map { makeSessionAdapter(for: $0) }
        adapter = replacement
        connectionState = networkAvailable == false ||
            (repairRequiredDeviceID != nil && repairRequiredDeviceID == currentDevice?.id) ? .unavailable : .connecting
        currentCapabilities = currentDevice?.capabilities ?? []
        pairingRequirement = .none
        if repairRequiredDeviceID == nil || repairRequiredDeviceID != currentDevice?.id {
            lastControlError = nil
        }

        if let previousAdapter { enqueueDisconnect(previousAdapter) }
        let barrier = backgroundDisconnect
        let epoch = sessionEpoch
        Task { @MainActor [weak self, replacement] in
            await barrier?.value

            guard let self, self.sessionEpoch == epoch else { return }

            if let replacement,
               self.adapter === replacement,
               self.currentDevice != nil {
                self.connect()
            } else if self.currentDevice == nil {
                self.connectionState = .connecting
            }
        }
    }

    private func startEventMonitoring(
        adapter: TVControlling,
        deviceID: String,
        stream: AsyncStream<TVAdapterEvent>
    ) {
        eventTask?.cancel()

        let epoch = sessionEpoch
        if let addresses = adapter.device.macAddresses {
            deviceStore.updateVerifiedMACAddresses(deviceID: deviceID, platform: adapter.device.platform, addresses: addresses)
        }
        known = TVKnownState(deviceID: deviceID)
        known.connected(with: adapter.liveState, at: Self.uptime)
        if let powerState = liveTVState.powerState { connectionState = powerState }
        readStateSoon(from: adapter, epoch: epoch, after: 0.3)

        eventTask = Task { @MainActor [weak self, adapter] in
            for await event in stream {
                guard !Task.isCancelled,
                      let self,
                      self.ownsSession(adapter, epoch: epoch),
                      self.currentDevice?.id == deviceID else {
                    return
                }

                self.handleAdapterEvent(
                    event,
                    adapter: adapter,
                    deviceID: deviceID
                )
            }
        }
    }

    private func handleAdapterEvent(
        _ event: TVAdapterEvent,
        adapter: TVControlling,
        deviceID: String
    ) {
        switch event {
        case .disconnected(let message):
            retireFailedSession(adapter)
            let problem = problem(for: TVControlError.unreachable, deviceID: deviceID)
            connectionProblem = problem
            log.add(.problem(problem), at: Self.uptime)
            connectionReport?.fail(problem)
            lastControlError =
                userFacingMessage(from: message)
            scheduleReconnect(
                adapter: adapter,
                deviceID: deviceID
            )

        case .powerStateChanged(let state):
            connectionState = state

        case .macAddressesChanged(let addresses):
            guard connectionState == .connected || connectionState == .off else { return }
            deviceStore.updateVerifiedMACAddresses(deviceID: deviceID, platform: adapter.device.platform, addresses: addresses)

        case .liveStateChanged(let state):
            // An optional state update must not resurrect a dead session.
            guard connectionState == .connected || connectionState == .off else { return }
            known.report(state, at: Self.uptime)
            if let powerState = state.powerState { connectionState = powerState }

        case .pairingRevoked(let message):
            reconnectTask?.cancel()
            reconnectTask = nil
            repairRequiredDeviceID = deviceID
            retireFailedSession(adapter)
            connectionProblem = .notAllowed
            log.add(.problem(.notAllowed), at: Self.uptime)
            connectionReport?.fail(.notAllowed)
            lastControlError = message ??
                "Your TV removed Orbit. Tap Reconnect and choose Allow on the TV."
        }
    }

    // Invalidate first, then tear down the old transport. Do not queue
    // releases behind stale key presses: the adapters drain their own
    // press ledgers on disconnect, even if the UI gesture has ended.
    private func retireFailedSession(_ adapter: TVControlling) {
        eventTask?.cancel()
        eventTask = nil
        connectTask?.cancel()
        connectTask = nil
        connectingDeviceID = nil
        invalidateSession()
        connectionState = .unavailable
        enqueueDisconnect(adapter)
    }

    private func enqueueDisconnect(_ adapter: TVControlling) {
        let previous = backgroundDisconnect
        backgroundDisconnect = Task {
            await previous?.value
            await adapter.disconnect()
        }
    }

    private func scheduleReconnect(
        adapter: TVControlling,
        deviceID: String
    ) {
        guard isForeground, networkAvailable != false,
              repairRequiredDeviceID != deviceID,
              !requiresPairing else {
            return
        }

        reconnectTask?.cancel()

        let delay = TVReconnectPolicy.delay(
            attempt: reconnectAttempt, isAsleep: connectionProblem == .asleep
        ) * Double.random(in: 0.85...1.0)
        reconnectAttempt = min(reconnectAttempt + 1, 10)

        reconnectTask = Task { @MainActor [weak self, adapter] in
            try? await Task.sleep(
                nanoseconds:
                    UInt64(delay * 1_000_000_000)
            )

            guard !Task.isCancelled,
                  let self,
                  self.isForeground, self.networkAvailable != false,
                  self.repairRequiredDeviceID != deviceID,
                  self.adapter === adapter,
                  self.currentDevice?.id == deviceID,
                  !self.requiresPairing,
                  self.connectionState == .unavailable else {
                return
            }

            self.reconnectTask = nil
            self.connect()
        }
    }

    private func shouldAttemptWake(error: Error, device: TVDevice) -> Bool {
        guard let controlError = error as? TVControlError else { return false }
        switch controlError {
        case .unreachable, .transport, .otherDevice: break
        default: return false
        }
        guard hasConnectedBefore(device.id), expectedIdentity(for: device) == device.id,
              !device.wakeAddresses.isEmpty else { return false }
        let now = Date()
        if let previous = lastWakeAttempt[device.id], now.timeIntervalSince(previous) < 30 { return false }
        lastWakeAttempt[device.id] = now
        return true
    }

    private func shouldSearchForEndpoint(error: Error, deviceID: String) -> Bool {
        if let error = error as? TVControlError {
            switch error {
            case .transport, .otherDevice, .unreachable, .permissionDenied, .invalidResponse: break
            default: return false
            }
        }
        // Searching the network costs battery. Each search without a result
        // makes the next one wait longer, and a sleeping TV waits longest.
        let now = Date()
        let previous = lastRecovery[deviceID]
        if let previous {
            let searches = connectionProblem == .asleep ? .max : previous.count
            guard now.timeIntervalSince(previous.date) >= TVReconnectPolicy.searchPause(searches: searches) else {
                return false
            }
        }
        lastRecovery[deviceID] = (now, (previous?.count ?? 0) + 1)
        return true
    }

    /// A TV counts as asleep only when it said that it was turning off.
    private func problem(for error: Error, deviceID: String) -> TVConnectionProblem {
        switch error as? TVControlError {
        case .permissionDenied: return .notAllowed
        case .unsupported, .invalidResponse: return .incompatible
        case .otherDevice: return .otherDevice
        default:
            let saidOff = known.deviceID == deviceID && known.values.powerState == .off &&
                known.knowledge(of: .power) != .unknown
            return saidOff ? .asleep : .unreachable
        }
    }

    func networkAvailabilityChanged(_ available: Bool) {
        guard networkAvailable != available else { return }
        networkAvailable = available
        log.add(available ? .networkBack : .networkLost, at: Self.uptime)
        if available {
            lastRecovery.removeAll()
            networkBecameAvailable()
            return
        }
        requestedWakeDeviceID = nil
        guard currentDevice != nil else { return }
        connectTask?.cancel()
        connectTask = nil
        reconnectTask?.cancel()
        reconnectTask = nil
        eventTask?.cancel()
        eventTask = nil
        connectingDeviceID = nil
        invalidateSession()
        pairingRequirement = .none
        connectionState = .unavailable
        connectionProblem = .noNetwork
        connectionReport?.fail(.noNetwork)
        if repairRequiredDeviceID != currentDevice?.id {
            lastControlError = TVConnectionProblem.noNetworkMessage
        }
        if let adapter { enqueueDisconnect(adapter) }
    }

    private func networkBecameAvailable() {
        guard isForeground,
              currentDevice != nil,
              connectionState == .unavailable,
              !requiresPairing,
              repairRequiredDeviceID != currentDevice?.id else {
            return
        }

        reconnectAttempt = 0
        reconnectTask?.cancel()
        reconnectTask = nil
        connect()
    }

    var localNetworkAccessLikelyDenied: Bool {
        connectionProblem == .localNetworkOff || lastControlError == TVConnectionProblem.localNetworkMessage
    }

    private func userFacingMessage(
        for error: Error
    ) -> String {
        if let controlError = error as? TVControlError {
            switch controlError {
            case .unsupported:
                return "This control isn’t supported by this TV."

            case .unreachable:
                return "Can’t reach your TV. Make sure it’s on and on the same Wi-Fi. If it’s off, turn it on with its own remote — Orbit will reconnect automatically."

            case .permissionDenied(let message):
                return message

            case .rejected(_, let message):
                return message ??
                    "The TV rejected that request. Try again."

            case .invalidResponse:
                return "Orbit received an unexpected response from the TV. Try reconnecting."

            case .otherDevice:
                return TVConnectionProblem.otherDeviceMessage

            case .transport(let message):
                return userFacingMessage(
                    from: message
                )
            }
        }

        let nsError = error as NSError

        if nsError.domain == NSURLErrorDomain {
            switch nsError.code {
            case NSURLErrorTimedOut:
                return "Your TV didn’t respond. Make sure it’s on and on the same Wi-Fi. Orbit will keep trying."

            case NSURLErrorNotConnectedToInternet,
                 NSURLErrorNetworkConnectionLost,
                 NSURLErrorCannotConnectToHost,
                 NSURLErrorCannotFindHost:
                return "Connection to the TV was lost. Orbit will keep trying to reconnect."

            default:
                break
            }
        }

        return userFacingMessage(
            from: error.localizedDescription
        )
    }

    private func userFacingMessage(
        from message: String?
    ) -> String {
        guard let message,
              !message.isEmpty else {
            return "The TV connection was interrupted. Orbit will keep trying to reconnect."
        }

        let lowered = message.lowercased()

        if lowered.contains("policydenied") ||
            lowered.contains("policy denied") ||
            lowered.contains("operation not permitted") ||
            lowered.contains("local network access") {
            return TVConnectionProblem.localNetworkMessage
        }

        if lowered.contains("timed out") ||
            lowered.contains("timeout") {
            return "Your TV didn’t respond. Make sure it’s on and on the same Wi-Fi. Orbit will keep trying."
        }

        if lowered.contains("network connection was lost") ||
            lowered.contains("could not connect") ||
            lowered.contains("cannot connect") ||
            lowered.contains("socket is not connected") ||
            lowered.contains("not connected to the internet") ||
            lowered.contains("connection reset") ||
            lowered.contains("connection refused") {
            return "Connection to the TV was lost. Orbit will keep trying to reconnect."
        }

        // Adapter-authored messages are already written for the user.
        if message.contains("Orbit") ||
            lowered.contains("pair") ||
            lowered.contains("approve") ||
            lowered.contains("denied") ||
            lowered.contains("revoked") {
            return message
        }

        return "Orbit couldn’t communicate with the TV. Try reconnecting, or find the TV again if its network address changed."
    }

    private func applyControlError(_ error: Error) {
        OrbitDiagnostics.shared.recordConnectionFailure(error)
        let message = userFacingMessage(for: error)
        lastControlError = message
        controlFailureCount += 1
        log.add(.pressFailed, at: Self.uptime)
        Haptics.shared.play(.failure)

        // Optional-command permission errors are not revocation; only the
        // adapter's explicit pairingRevoked event may park the session.
        if let controlError = error as? TVControlError,
           !controlError.affectsConnectionState { return }

        if let adapter, let deviceID = currentDevice?.id {
            retireFailedSession(adapter)
            connectionProblem = problem(for: error, deviceID: deviceID)
            lastControlError = message
            scheduleReconnect(adapter: adapter, deviceID: deviceID)
        } else {
            invalidateSession()
            connectionState = .unavailable
        }
    }
}

import XCTest
@testable import Orbit

/// What a customer keeps when they update. The records below were written by
/// the oldest Orbit source on hand (commit 2cb6a30), not by today's code.
@MainActor
final class UpdateTests: XCTestCase {
    private let samsungID = "samsung-uuid:11111111-2222-3333-4444-555555555555"
    private let boxID = "androidtv-abababababababababababababababab"
    private var kept: [String: Any] = [:]
    private let keys = [
        "orbit.onboardingCompleted", "orbit.darkMode", "orbit.hapticsEnabled", "orbit.keepScreenAwake",
        "orbit.selectedDeviceID", "orbit.savedDevices", "orbit.freeDeviceID", "orbit.lastConnectedAt",
        "orbit.lastReachedTV", "orbit.remoteCustomization", "orbit.remoteFavorites", "orbit.pairedHistoryIDs",
        "orbit.installationInitialized", "orbit.postPairingPaywallShown", "orbit.savedDevicesRecovery"
    ]

    override func setUp() async throws {
        for key in keys {
            kept[key] = UserDefaults.standard.object(forKey: key)
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    override func tearDown() async throws {
        for key in keys { UserDefaults.standard.set(kept[key], forKey: key) }
    }

    private func writeOldRecords() {
        let defaults = UserDefaults.standard
        let records = [
            "orbit.savedDevices": #"[{"capabilities":["volume"],"discoveryID":"samsung-old-alias","host":"192.168.1.20","id":"samsung-uuid:11111111-2222-3333-4444-555555555555","name":"Living Room TV","platform":"samsung","port":8002,"roomName":"Living Room"},{"capabilities":["volume"],"host":"192.168.1.21","id":"androidtv-abababababababababababababababab","name":"X96Q","platform":"androidTV","port":6466}]"#,
            "orbit.lastReachedTV": #"{"host":"192.168.1.20","lastConnectedAt":800000000,"name":"Living Room TV","platformRawValue":"samsung","port":8002}"#,
            "orbit.remoteCustomization": #"{"defaultMode":"touchpad","showApps":true,"showInput":true,"showKeyboard":true,"showPlayback":false}"#,
            "orbit.remoteFavorites": #"{"samsung-uuid:11111111-2222-3333-4444-555555555555":[{"kind":"app","name":"Netflix","targetID":"3201907018807"}]}"#
        ]
        for (key, text) in records { defaults.set(Data(text.utf8), forKey: key) }
        defaults.set(samsungID, forKey: "orbit.selectedDeviceID")
        defaults.set(samsungID, forKey: "orbit.freeDeviceID")
        defaults.set([samsungID: 1_700_000_000.0], forKey: "orbit.lastConnectedAt")
        defaults.set(true, forKey: "orbit.onboardingCompleted")
        defaults.set(true, forKey: "orbit.darkMode")
        defaults.set(false, forKey: "orbit.keepScreenAwake")
    }

    func testAnUpdateKeepsTVsSettingsAndFavorites() throws {
        writeOldRecords()
        var clearedKeys = false
        KeychainStore.prepareForCurrentInstall { clearedKeys = true }
        XCTAssertFalse(clearedKeys, "An update must not remove saved pairing keys")

        let model = AppModel(purchases: PurchaseManager(owned: { [] }))
        XCTAssertEqual(model.deviceStore.devices.map(\.id), [samsungID, boxID])
        XCTAssertEqual(model.deviceStore.devices.map(\.name), ["Living Room TV", "X96Q"])
        XCTAssertEqual(model.currentDevice?.roomName, "Living Room")
        XCTAssertEqual(model.currentDevice?.id, samsungID)
        XCTAssertTrue(try model.canUse(XCTUnwrap(model.currentDevice)))
        XCTAssertEqual(model.lastConnectedDate(for: samsungID), Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertEqual(model.discovery.lastReachedRecord?.host, "192.168.1.20")
        XCTAssertEqual(model.customization.preferences.defaultMode, .touchpad)
        XCTAssertFalse(model.customization.preferences.showPlayback)
        XCTAssertEqual(model.favorites.favorites(for: samsungID, kind: .app).map(\.name), ["Netflix"])
        XCTAssertTrue(UserDefaults.standard.bool(forKey: AppSettings.Keys.onboardingCompleted))
        XCTAssertTrue(UserDefaults.standard.bool(forKey: AppSettings.Keys.darkMode))
        XCTAssertFalse(UserDefaults.standard.bool(forKey: AppSettings.Keys.keepScreenAwake))
    }

    /// A box paired before Orbit kept dates still holds the Free place.
    func testAnOldPairedTVWithoutADateKeepsTheFreePlace() throws {
        writeOldRecords()
        UserDefaults.standard.removeObject(forKey: "orbit.lastConnectedAt")
        UserDefaults.standard.set(boxID, forKey: "orbit.freeDeviceID")
        let model = AppModel(purchases: PurchaseManager(owned: { [] }))
        let other = try XCTUnwrap(model.deviceStore.devices.first { $0.id == samsungID })
        XCTAssertFalse(model.canChoose(other))
    }

    /// The names and contents of pairing keys, as the older source wrote them.
    func testSavedPairingKeysAreStillFound() throws {
        let samsung = TVDevice(id: "samsung-update-test", name: "TV", platform: .samsung, host: "192.0.2.1")
        let lg = TVDevice(id: "lg-update-test", name: "TV", platform: .lgWebOS, host: "192.0.2.2")
        let old = ["pairing.samsung.samsung-update-test": #"{"token":"t"}"#, "pairing.lgWebOS.lg-update-test": #"{"clientKey":"k"}"#]
        defer { old.keys.forEach(KeychainStore.remove) }
        do {
            for (key, text) in old { try KeychainStore.set(Data(text.utf8), for: key) }
        } catch KeychainStore.KeychainError.unexpectedStatus(-34018) {
            throw XCTSkip("An unsigned test app has no Keychain")
        }
        XCTAssertTrue(SamsungTizenAdapter.hasStoredCredential(for: samsung))
        XCTAssertTrue(LGWebOSAdapter.hasStoredCredential(for: lg))
    }
}

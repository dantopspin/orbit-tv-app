import XCTest
@testable import Orbit

/// Covers the saved TVs behind Your TVs: when each was last used, the
/// order they are listed in, and forgetting one.
@MainActor
final class PairingHistoryTests: XCTestCase {
    private let managedKeys: [String] = [
        AppSettings.Keys.savedDevices,
        AppSettings.Keys.selectedDeviceID,
        AppSettings.Keys.freeDeviceID,
        AppSettings.Keys.lastConnectedAt,
        AppSettings.Keys.lastReachedTV,
        AppSettings.Keys.pairedHistoryIDs,
    ]

    override func setUp() {
        super.setUp()
        clearManagedKeys()
    }

    override func tearDown() {
        clearManagedKeys()
        super.tearDown()
    }

    private func clearManagedKeys() {
        for key in managedKeys {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    // MARK: - Helpers

    private func makeTV(_ id: String) -> TVDevice {
        TVDevice(
            id: id,
            name: "TV \(id)",
            platform: .samsung,
            host: "192.0.2.\(id.unicodeScalars.last!.value)",
            roomName: "Room \(id)"
        )
    }

    /// Four saved TVs, used in the order B, C, A. D was never used and
    /// A is the one in use.
    private func makeModelWithFourTVs() -> AppModel {
        let appModel = AppModel.offline()

        for id in ["tv-d", "tv-c", "tv-b", "tv-a"] {
            appModel.deviceStore.addOrUpdate(makeTV(id))
        }

        let now = Date.now
        appModel.markConnected("tv-b", at: now.addingTimeInterval(-300))
        appModel.markConnected("tv-c", at: now.addingTimeInterval(-200))
        appModel.markConnected("tv-a", at: now.addingTimeInterval(-100))

        return appModel
    }

    // MARK: - Last used

    func testOtherTVsAreListedLastUsedFirst() {
        let appModel = makeModelWithFourTVs()

        XCTAssertEqual(appModel.currentDevice?.id, "tv-a")
        XCTAssertEqual(
            appModel.otherSavedTVs.map(\.id),
            ["tv-c", "tv-b", "tv-d"]
        )
    }

    func testEverySavedTVKeepsItsLastUsedTimeAfterRelaunch() {
        let appModel = makeModelWithFourTVs()
        appModel.markConnected("tv-d")

        let relaunched = AppModel.offline()

        for id in ["tv-a", "tv-b", "tv-c", "tv-d"] {
            XCTAssertNotNil(relaunched.lastConnectedDate(for: id), id)
        }
        XCTAssertEqual(
            relaunched.otherSavedTVs.map(\.id),
            ["tv-d", "tv-c", "tv-b"]
        )
    }

    func testTimesOfTVsThatAreNoLongerSavedAreDropped() {
        let appModel = makeModelWithFourTVs()

        appModel.markConnected("tv-unknown")

        XCTAssertNil(appModel.lastConnectedDate(for: "tv-unknown"))
        XCTAssertNotNil(appModel.lastConnectedDate(for: "tv-a"))
    }

    /// TVs paired before connection dates existed keep the protection
    /// against another device taking over their address.
    func testTVsPairedByAnOlderVersionStillCountAsConnected() {
        UserDefaults.standard.set(
            ["tv-a"],
            forKey: AppSettings.Keys.pairedHistoryIDs
        )
        let appModel = AppModel.offline()
        appModel.deviceStore.addOrUpdate(makeTV("tv-b"))
        appModel.deviceStore.addOrUpdate(makeTV("tv-a"))

        XCTAssertTrue(appModel.hasConnectedBefore("tv-a"))
        XCTAssertFalse(appModel.hasConnectedBefore("tv-b"))

        appModel.forget(makeTV("tv-a"))

        XCTAssertFalse(appModel.hasConnectedBefore("tv-a"))
        XCTAssertFalse(AppModel.offline().hasConnectedBefore("tv-a"))
    }

    func testAnUnreadableTVListDoesNotLoseLastUsedTimes() {
        UserDefaults.standard.set(
            Data("not a list".utf8),
            forKey: AppSettings.Keys.savedDevices
        )
        UserDefaults.standard.set(
            ["tv-a": 1_700_000_000.0],
            forKey: AppSettings.Keys.lastConnectedAt
        )
        let appModel = AppModel.offline()

        appModel.markConnected("tv-b")

        XCTAssertNotNil(AppModel.offline().lastConnectedDate(for: "tv-a"))
    }

    // MARK: - Forget

    func testForgettingAnotherTVLeavesTheCurrentOneAlone() {
        let appModel = makeModelWithFourTVs()
        let stateBefore = appModel.connectionState

        appModel.forget(makeTV("tv-c"))

        XCTAssertEqual(appModel.currentDevice?.id, "tv-a")
        XCTAssertEqual(appModel.connectionState, stateBefore)
        XCTAssertEqual(appModel.otherSavedTVs.map(\.id), ["tv-b", "tv-d"])
        XCTAssertNil(appModel.lastConnectedDate(for: "tv-c"))

        let relaunched = AppModel.offline()
        XCTAssertFalse(relaunched.deviceStore.devices.contains { $0.id == "tv-c" })
        XCTAssertNil(relaunched.lastConnectedDate(for: "tv-c"))
    }

    func testForgettingTheCurrentTVMovesToTheLastUsedOne() {
        let appModel = makeModelWithFourTVs()
        UserDefaults.standard.set("tv-a", forKey: AppSettings.Keys.freeDeviceID)

        appModel.forget(makeTV("tv-a"))

        XCTAssertEqual(appModel.currentDevice?.id, "tv-c")
        XCTAssertEqual(appModel.otherSavedTVs.map(\.id), ["tv-b", "tv-d"])
        // The free plan's one TV follows, so it never points at nothing.
        XCTAssertEqual(
            UserDefaults.standard.string(forKey: AppSettings.Keys.freeDeviceID),
            "tv-c"
        )
    }

    func testForgettingTheOnlyTVLeavesNone() {
        let appModel = AppModel.offline()
        appModel.deviceStore.addOrUpdate(makeTV("tv-a"))

        appModel.forget(makeTV("tv-a"))

        XCTAssertNil(appModel.currentDevice)
        XCTAssertTrue(appModel.otherSavedTVs.isEmpty)
        XCTAssertNil(
            UserDefaults.standard.string(forKey: AppSettings.Keys.freeDeviceID)
        )
    }

    func testForgettingATVAlsoRemovesItFromFindTV() {
        LastReachedTVStore.save(makeTV("tv-a"))
        let appModel = makeModelWithFourTVs()

        appModel.forget(makeTV("tv-b"))
        XCTAssertNotNil(appModel.discovery.lastReachedRecord)

        appModel.forget(makeTV("tv-a"))
        XCTAssertNil(appModel.discovery.lastReachedRecord)
        XCTAssertNil(LastReachedTVStore.load())
    }
}

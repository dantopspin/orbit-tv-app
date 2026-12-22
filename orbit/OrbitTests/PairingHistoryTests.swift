import XCTest
@testable import Orbit

/// Covers the recent-TV pairing history: capping and ordering,
/// persistence across launches, forgetting with the undo window, the
/// post-forget launch suppression, and clearing the suggestions.
@MainActor
final class PairingHistoryTests: XCTestCase {
    private let managedKeys: [String] = [
        AppSettings.Keys.pairedHistoryIDs,
        AppSettings.Keys.lastPairedDeviceID,
        AppSettings.Keys.autoConnectSuppressed,
        AppSettings.Keys.savedDevices,
        AppSettings.Keys.selectedDeviceID,
        AppSettings.Keys.freeDeviceID,
        AppSettings.Keys.lastConnectedAt,
        AppSettings.Keys.pinnedRecentDeviceIDs,
        AppSettings.Keys.recentSortOrder,
    ]

    override func setUp() {
        super.setUp()

        for key in managedKeys {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    override func tearDown() {
        for key in managedKeys {
            UserDefaults.standard.removeObject(forKey: key)
        }

        super.tearDown()
    }

    // MARK: - Helpers

    private func makeTV(
        _ id: String,
        name: String,
        host: String,
        platform: TVPlatform = .samsung,
        roomName: String? = nil
    ) -> TVDevice {
        TVDevice(
            id: id,
            name: name,
            platform: platform,
            host: host,
            roomName: roomName
        )
    }

    /// Builds an AppModel with three saved TVs — A (Samsung, living
    /// room) and B (LG, bedroom) plus a second "Living Room TV" C
    /// (Google TV) — and a pairing history A → B → C, where C was
    /// paired most recently and is selected.
    private func makeModelWithThreeTVs() -> AppModel {
        let appModel = AppModel()

        appModel.deviceStore.addOrUpdate(
            makeTV(
                "tv-a",
                name: "Living Room TV",
                host: "192.168.1.10",
                roomName: "Living Room"
            )
        )
        appModel.deviceStore.addOrUpdate(
            makeTV(
                "tv-b",
                name: "Bedroom TV",
                host: "192.168.1.11",
                platform: .lgWebOS,
                roomName: "Bedroom"
            )
        )
        appModel.deviceStore.addOrUpdate(
            makeTV(
                "tv-c",
                name: "Living Room TV",
                host: "192.168.1.12",
                platform: .androidTV,
                roomName: "Den"
            )
        )
        appModel.deviceStore.select(
            makeTV(
                "tv-c",
                name: "Living Room TV",
                host: "192.168.1.12",
                platform: .androidTV,
                roomName: "Den"
            )
        )

        appModel.markLastPairedDevice("tv-a")
        appModel.markLastPairedDevice("tv-b")
        appModel.markLastPairedDevice("tv-c")

        return appModel
    }

    /// Lets the forget teardown task (adapter disconnect + state reset)
    /// run on the main actor.
    private func settleState() async {
        for _ in 0..<5 {
            await Task.yield()
        }
    }

    // MARK: - History

    func testMarkKeepsMostRecentFirstAndCapsAtThree() {
        let appModel = AppModel()

        appModel.markLastPairedDevice("tv-a")
        appModel.markLastPairedDevice("tv-b")
        appModel.markLastPairedDevice("tv-c")
        appModel.markLastPairedDevice("tv-d")

        XCTAssertEqual(
            appModel.pairedHistoryIDs,
            ["tv-d", "tv-c", "tv-b"]
        )
        XCTAssertEqual(
            appModel.lastPairedDeviceID,
            "tv-d"
        )
    }

    func testMarkingExistingTVMovesItToFrontWithoutDuplicates() {
        let appModel = AppModel()

        appModel.markLastPairedDevice("tv-a")
        appModel.markLastPairedDevice("tv-b")
        appModel.markLastPairedDevice("tv-a")

        XCTAssertEqual(
            appModel.pairedHistoryIDs,
            ["tv-a", "tv-b"]
        )
    }

    func testHistoryOrderSurvivesANewAppModelLaunch() {
        let appModel = makeModelWithThreeTVs()

        XCTAssertEqual(
            appModel.pairedHistoryIDs,
            ["tv-c", "tv-b", "tv-a"]
        )

        // A second launch: a fresh AppModel loads the persisted order
        // unchanged and resolves it against the saved TVs.
        let relaunched = AppModel()

        XCTAssertEqual(
            relaunched.pairedHistoryIDs,
            ["tv-c", "tv-b", "tv-a"]
        )
        XCTAssertEqual(
            relaunched.recentPairedDevices.map(\.id),
            ["tv-c", "tv-b", "tv-a"]
        )
        XCTAssertEqual(
            UserDefaults.standard.stringArray(
                forKey: AppSettings.Keys.pairedHistoryIDs
            ),
            ["tv-c", "tv-b", "tv-a"]
        )
    }

    func testLegacySingleTVRecordMigratesIntoHistory() {
        UserDefaults.standard.set(
            "tv-legacy",
            forKey: AppSettings.Keys.lastPairedDeviceID
        )

        let appModel = AppModel()

        XCTAssertEqual(
            appModel.pairedHistoryIDs,
            ["tv-legacy"]
        )
        XCTAssertEqual(
            UserDefaults.standard.stringArray(
                forKey: AppSettings.Keys.pairedHistoryIDs
            ),
            ["tv-legacy"]
        )
    }

    // MARK: - Forget and Undo

    func testForgetRemovesForgottenTVKeepsOthersAndSetsSuppression() async {
        let appModel = makeModelWithThreeTVs()

        appModel.forgetLastPairedDevice()

        // Only the forgotten (most recent) TV leaves the history.
        XCTAssertEqual(
            appModel.pairedHistoryIDs,
            ["tv-b", "tv-a"]
        )
        XCTAssertEqual(
            appModel.lastPairedDeviceID,
            "tv-b"
        )
        XCTAssertTrue(appModel.autoConnectSuppressed)
        XCTAssertTrue(
            UserDefaults.standard.bool(
                forKey: AppSettings.Keys.autoConnectSuppressed
            )
        )

        let undo = appModel.pendingForgetUndo
        XCTAssertNotNil(undo)
        XCTAssertEqual(undo?.deviceID, "tv-c")
        XCTAssertEqual(undo?.deviceName, "Living Room TV")
        XCTAssertEqual(undo?.historyIDs, ["tv-c", "tv-b", "tv-a"])

        await settleState()

        // The live session belonged to the forgotten TV: the remote
        // settles in the empty pairing state.
        XCTAssertEqual(appModel.connectionState, .unavailable)
    }

    func testUndoWithinWindowRestoresHistoryAndSuppression() async {
        let appModel = makeModelWithThreeTVs()

        appModel.forgetLastPairedDevice()
        await settleState()

        appModel.undoForget()

        XCTAssertNil(appModel.pendingForgetUndo)
        XCTAssertFalse(appModel.autoConnectSuppressed)
        XCTAssertFalse(
            UserDefaults.standard.bool(
                forKey: AppSettings.Keys.autoConnectSuppressed
            )
        )
        XCTAssertEqual(
            appModel.pairedHistoryIDs,
            ["tv-c", "tv-b", "tv-a"]
        )
        XCTAssertEqual(
            UserDefaults.standard.stringArray(
                forKey: AppSettings.Keys.pairedHistoryIDs
            ),
            ["tv-c", "tv-b", "tv-a"]
        )
        XCTAssertEqual(
            UserDefaults.standard.string(
                forKey: AppSettings.Keys.lastPairedDeviceID
            ),
            "tv-c"
        )
        XCTAssertEqual(appModel.lastPairedDevice?.id, "tv-c")
        XCTAssertEqual(appModel.recentPairedDevices.count, 3)
    }

    func testExpiryClearsUndoWithoutRestoring() {
        let appModel = makeModelWithThreeTVs()

        appModel.forgetLastPairedDevice()
        appModel.expireForgetUndo()

        XCTAssertNil(appModel.pendingForgetUndo)
        XCTAssertTrue(appModel.autoConnectSuppressed)
        XCTAssertEqual(
            appModel.pairedHistoryIDs,
            ["tv-b", "tv-a"]
        )
    }

    func testForgetWithoutStoredPairingDoesNothing() {
        let appModel = AppModel()

        appModel.forgetLastPairedDevice()

        XCTAssertNil(appModel.pendingForgetUndo)
        XCTAssertFalse(appModel.autoConnectSuppressed)
    }

    func testSuppressedLaunchSettlesInEmptyPairingState() {
        let firstLaunch = makeModelWithThreeTVs()
        firstLaunch.forgetLastPairedDevice()

        // The next launch: the empty pairing state instead of a
        // "Connecting…" attempt at the forgotten TV.
        let secondLaunch = AppModel()

        XCTAssertTrue(secondLaunch.autoConnectSuppressed)
        XCTAssertEqual(secondLaunch.connectionState, .unavailable)
        XCTAssertEqual(secondLaunch.currentDevice?.id, "tv-c")
    }

    func testExplicitConnectLiftsSuppression() {
        UserDefaults.standard.set(
            true,
            forKey: AppSettings.Keys.autoConnectSuppressed
        )

        let appModel = AppModel()
        XCTAssertTrue(appModel.autoConnectSuppressed)

        appModel.connectFromUserAction()

        XCTAssertFalse(appModel.autoConnectSuppressed)
        XCTAssertNil(
            UserDefaults.standard.object(
                forKey: AppSettings.Keys.autoConnectSuppressed
            )
        )
    }

    // MARK: - Clear Recent TVs

    func testClearRecentRemovesAllHistoryButKeepsSuppression() async {
        let appModel = makeModelWithThreeTVs()
        appModel.forgetLastPairedDevice()

        appModel.clearRecentPairedDevices()

        XCTAssertEqual(appModel.pairedHistoryIDs, [])
        XCTAssertNil(appModel.lastPairedDeviceID)
        XCTAssertEqual(
            UserDefaults.standard.stringArray(
                forKey: AppSettings.Keys.pairedHistoryIDs
            ),
            []
        )
        XCTAssertNil(
            UserDefaults.standard.string(
                forKey: AppSettings.Keys.lastPairedDeviceID
            )
        )
        XCTAssertTrue(appModel.recentPairedDevices.isEmpty)

        // Clearing suggestions is not forgetting: the suppression from
        // the forget and the open undo window are untouched.
        XCTAssertTrue(appModel.autoConnectSuppressed)
        XCTAssertNotNil(appModel.pendingForgetUndo)
    }

    func testClearRecentOnEmptyHistoryDoesNothing() {
        let appModel = AppModel()

        appModel.clearRecentPairedDevices()

        XCTAssertEqual(appModel.pairedHistoryIDs, [])
        XCTAssertNil(
            UserDefaults.standard.object(
                forKey: AppSettings.Keys.pairedHistoryIDs
            )
        )
    }

    // MARK: - Pins

    func testPinToggleLeadsRecentDevicesAndPersists() {
        let appModel = makeModelWithThreeTVs()

        appModel.togglePin(for: "tv-b")

        XCTAssertTrue(appModel.isPinned("tv-b"))
        XCTAssertEqual(
            appModel.recentPairedDevices.map(\.id),
            ["tv-b", "tv-c", "tv-a"]
        )
        XCTAssertEqual(
            UserDefaults.standard.stringArray(
                forKey: AppSettings.Keys.pinnedRecentDeviceIDs
            ),
            ["tv-b"]
        )

        // The pin leads the section after a relaunch too.
        let relaunched = AppModel()

        XCTAssertTrue(relaunched.isPinned("tv-b"))
        XCTAssertEqual(
            relaunched.recentPairedDevices.map(\.id),
            ["tv-b", "tv-c", "tv-a"]
        )
    }

    func testUnpinRestoresHistoryOrder() {
        let appModel = makeModelWithThreeTVs()

        appModel.togglePin(for: "tv-b")
        appModel.togglePin(for: "tv-b")

        XCTAssertFalse(appModel.isPinned("tv-b"))
        XCTAssertEqual(
            appModel.recentPairedDevices.map(\.id),
            ["tv-c", "tv-b", "tv-a"]
        )
    }

    func testForgetPrunesPinAndTimestampUndoRestoresTimestamp() async {
        let appModel = makeModelWithThreeTVs()
        appModel.togglePin(for: "tv-c")

        let lastConnectedBefore = appModel.lastConnectedDate(
            for: "tv-c"
        )
        XCTAssertNotNil(lastConnectedBefore)

        appModel.forgetLastPairedDevice()
        await settleState()

        // A pin and its timestamp only make sense while the TV is
        // still suggested.
        XCTAssertFalse(appModel.isPinned("tv-c"))
        XCTAssertNil(appModel.lastConnectedDate(for: "tv-c"))

        appModel.undoForget()

        // The history and the last-connected time come back; the pin
        // stays off (it was pruned at forget time).
        XCTAssertEqual(
            appModel.pairedHistoryIDs,
            ["tv-c", "tv-b", "tv-a"]
        )
        XCTAssertEqual(
            appModel.lastConnectedDate(for: "tv-c"),
            lastConnectedBefore
        )
        XCTAssertFalse(appModel.isPinned("tv-c"))
    }

    func testClearRecentAlsoClearsPins() {
        let appModel = makeModelWithThreeTVs()
        appModel.togglePin(for: "tv-a")

        appModel.clearRecentPairedDevices()

        XCTAssertEqual(appModel.pinnedRecentIDs, [])
        XCTAssertEqual(
            UserDefaults.standard.stringArray(
                forKey: AppSettings.Keys.pinnedRecentDeviceIDs
            ),
            []
        )
    }

    func testNewPairingPrunesTimestampsOfDroppedHistoryEntries() {
        let appModel = AppModel()

        appModel.markLastPairedDevice("tv-a")
        appModel.markLastPairedDevice("tv-b")
        appModel.markLastPairedDevice("tv-c")
        appModel.markLastPairedDevice("tv-d")

        // tv-a fell out of the capped history: no timestamp kept.
        XCTAssertNotNil(
            appModel.lastConnectedDate(for: "tv-d")
        )
        XCTAssertNotNil(
            appModel.lastConnectedDate(for: "tv-c")
        )
        XCTAssertNotNil(
            appModel.lastConnectedDate(for: "tv-b")
        )
        XCTAssertNil(appModel.lastConnectedDate(for: "tv-a"))
    }

    // MARK: - Sort order

    func testAlphabeticalSortIgnoresPinsAndHistoryOrder() {
        let appModel = AppModel()

        appModel.deviceStore.addOrUpdate(
            makeTV(
                "tv-z",
                name: "Zebra TV",
                host: "192.168.1.30"
            )
        )
        appModel.deviceStore.addOrUpdate(
            makeTV(
                "tv-a",
                name: "Alpha TV",
                host: "192.168.1.31"
            )
        )
        appModel.deviceStore.addOrUpdate(
            makeTV(
                "tv-m",
                name: "Mike TV",
                host: "192.168.1.32"
            )
        )

        appModel.markLastPairedDevice("tv-z")
        appModel.markLastPairedDevice("tv-a")
        appModel.markLastPairedDevice("tv-m")
        appModel.togglePin(for: "tv-z")

        // Recent mode: the pinned TV leads, then history order.
        XCTAssertEqual(
            appModel.recentPairedDevices.map(\.id),
            ["tv-z", "tv-m", "tv-a"]
        )

        appModel.setRecentSortOrder(.alphabetical)

        XCTAssertEqual(
            appModel.recentPairedDevices.map(\.id),
            ["tv-a", "tv-m", "tv-z"]
        )
    }

    func testSortOrderPersistsAcrossRelaunch() {
        let appModel = makeModelWithThreeTVs()
        appModel.setRecentSortOrder(.alphabetical)

        // A fresh model — the next launch — reads the stored choice.
        let relaunched = AppModel()

        XCTAssertEqual(
            relaunched.recentSortOrder,
            .alphabetical
        )

        let reordered = relaunched.recentPairedDevices

        // Bedroom TV sorts first; the two "Living Room TV" rows tie,
        // so only the count and the leader are asserted.
        XCTAssertEqual(reordered.count, 3)
        XCTAssertEqual(reordered.first?.id, "tv-b")
    }

    // MARK: - Forgetting one recent TV

    func testForgetSpecificDeviceOnlyDropsThatTV() async {
        let appModel = makeModelWithThreeTVs()

        // tv-b sits in the middle of the history.
        appModel.forgetPairedDevice("tv-b")
        await settleState()

        XCTAssertEqual(
            appModel.pairedHistoryIDs,
            ["tv-c", "tv-a"]
        )
        XCTAssertNil(appModel.lastConnectedDate(for: "tv-b"))

        // The undo record names the forgotten TV and the history it
        // came from.
        XCTAssertEqual(
            appModel.pendingForgetUndo?.deviceID,
            "tv-b"
        )
        XCTAssertEqual(
            appModel.pendingForgetUndo?.historyIDs,
            ["tv-c", "tv-b", "tv-a"]
        )

        // Undo brings the pairing record back.
        appModel.undoForget()

        XCTAssertEqual(
            appModel.pairedHistoryIDs,
            ["tv-c", "tv-b", "tv-a"]
        )
    }

    func testForgetIgnoresDeviceOutsideHistory() async {
        let appModel = makeModelWithThreeTVs()

        appModel.forgetPairedDevice("tv-not-in-history")
        await settleState()

        XCTAssertEqual(
            appModel.pairedHistoryIDs,
            ["tv-c", "tv-b", "tv-a"]
        )
        XCTAssertNil(appModel.pendingForgetUndo)
    }

    // MARK: - Dragging pins into a new order

    func testReorderPinsPersistsDraggedOrder() {
        let appModel = makeModelWithThreeTVs()
        appModel.togglePin(for: "tv-a")
        appModel.togglePin(for: "tv-b")

        // Pins lead in the order they were pinned: A then B.
        XCTAssertEqual(
            appModel.recentPairedDevices.map(\.id),
            ["tv-a", "tv-b", "tv-c"]
        )

        // Drag A (row 0) below B. In move(fromOffsets:toOffset:) terms
        // the destination is the pre-move offset before which the
        // dragged row is inserted — moving row 0 below row 1 is
        // destination 2, not 1 (destination 1, the following row's own
        // offset, is a documented no-op).
        appModel.reorderRecentDevices(
            from: IndexSet(integer: 0),
            to: 2
        )

        XCTAssertEqual(
            appModel.recentPairedDevices.map(\.id),
            ["tv-b", "tv-a", "tv-c"]
        )
        XCTAssertEqual(
            appModel.pinnedRecentIDs,
            ["tv-b", "tv-a"]
        )

        // The pairing history itself never moves.
        XCTAssertEqual(
            appModel.pairedHistoryIDs,
            ["tv-c", "tv-b", "tv-a"]
        )

        // A fresh model — the next launch — keeps the dragged order.
        let relaunched = AppModel()

        XCTAssertEqual(
            relaunched.recentPairedDevices.map(\.id),
            ["tv-b", "tv-a", "tv-c"]
        )
    }

    func testReorderIgnoresUnpinnedRowsAndAlphabeticalMode() {
        let appModel = makeModelWithThreeTVs()

        // Nothing is pinned, so no row may be dragged.
        appModel.reorderRecentDevices(
            from: IndexSet(integer: 0),
            to: 1
        )

        XCTAssertEqual(
            appModel.recentPairedDevices.map(\.id),
            ["tv-c", "tv-b", "tv-a"]
        )
        XCTAssertEqual(appModel.pinnedRecentIDs, [])

        appModel.setRecentSortOrder(.alphabetical)
        appModel.togglePin(for: "tv-b")
        let alphabetical = appModel.recentPairedDevices

        // Alphabetical mode ignores drags entirely.
        appModel.reorderRecentDevices(
            from: IndexSet(integer: 0),
            to: 2
        )

        XCTAssertEqual(
            appModel.recentPairedDevices.map(\.id),
            alphabetical.map(\.id)
        )
        XCTAssertEqual(appModel.isPinned("tv-b"), true)
    }

    func testUnpinKeepsConnectionStateAndHistory() {
        let appModel = makeModelWithThreeTVs()
        appModel.togglePin(for: "tv-a")
        appModel.togglePin(for: "tv-b")

        let connectionBefore = appModel.connectionState
        let selectedBefore = appModel.currentDevice?.id

        // Swiping a pinned row away unpins it: the row drops back
        // into the recent list, the connection and the pairing
        // history stay untouched.
        appModel.togglePin(for: "tv-a")

        XCTAssertEqual(appModel.isPinned("tv-a"), false)
        XCTAssertEqual(appModel.isPinned("tv-b"), true)
        XCTAssertEqual(
            appModel.recentPairedDevices.map(\.id),
            ["tv-b", "tv-c", "tv-a"]
        )
        XCTAssertEqual(appModel.currentDevice?.id, selectedBefore)
        XCTAssertEqual(appModel.connectionState, connectionBefore)
        XCTAssertEqual(
            appModel.pairedHistoryIDs,
            ["tv-c", "tv-b", "tv-a"]
        )
        XCTAssertNotNil(
            appModel.lastConnectedDate(for: "tv-a"),
            "unpinning must not clear the last-connected stamp"
        )

        // The unpin survives a relaunch.
        let relaunched = AppModel()

        XCTAssertEqual(relaunched.pinnedRecentIDs, ["tv-b"])
        XCTAssertEqual(
            relaunched.recentPairedDevices.map(\.id),
            ["tv-b", "tv-c", "tv-a"]
        )
    }
}

import XCTest
@testable import Orbit

final class SSDPResponseTests: XCTestCase {
    func testParsesRokuResponseAndCanonicalizesUSN() throws {
        let payload = """
        HTTP/1.1 200 OK\r
        LOCATION: http://192.168.1.24:8060/\r
        ST: roku:ecp\r
        USN: uuid:roku:ecp:ABC123::roku:ecp\r
        SERVER: Roku/14.0 UPnP/1.0\r
        \r
        """

        let response = try XCTUnwrap(
            SSDPResponse.parse(
                data: Data(payload.utf8)
            )
        )

        XCTAssertEqual(
            response.location.host,
            "192.168.1.24"
        )
        XCTAssertEqual(
            response.location.port,
            8060
        )
        XCTAssertEqual(
            response.platformHint,
            .roku
        )
        XCTAssertEqual(
            response.canonicalUSN,
            "uuid:roku:ecp:abc123"
        )

        let discoveredID =
            "roku-\(response.canonicalUSN ?? "fallback")"
        XCTAssertEqual(
            discoveredID,
            "roku-uuid:roku:ecp:abc123"
        )
    }

    func testRejectsResponseWithoutLocation() {
        let payload = """
        HTTP/1.1 200 OK\r
        ST: ssdp:all\r
        USN: uuid:missing-location\r
        \r
        """

        XCTAssertNil(
            SSDPResponse.parse(
                data: Data(payload.utf8)
            )
        )
    }

    func testSamsungFingerprintIsRecognized() throws {
        let payload = """
        HTTP/1.1 200 OK\r
        LOCATION: http://192.168.1.50:8001/api/v2/\r
        ST: urn:samsung.com:device:RemoteControlReceiver:1\r
        USN: uuid:samsung-tv-123::urn:samsung.com:device:RemoteControlReceiver:1\r
        SERVER: Samsung Tizen\r
        \r
        """

        let response = try XCTUnwrap(
            SSDPResponse.parse(
                data: Data(payload.utf8)
            )
        )

        XCTAssertEqual(
            response.platformHint,
            .samsung
        )
    }
}

@MainActor
final class DeviceStoreTests: XCTestCase {
    func testReconcileMigratesSelectionAndFreeDeviceID() {
        clearDeviceDefaults()
        defer { clearDeviceDefaults() }

        let store = DeviceStore()

        let provisional = TVDevice(
            id: "samsung-192.168.1.10",
            name: "Samsung TV",
            platform: .samsung,
            host: "192.168.1.10"
        )

        store.addOrUpdate(provisional)

        UserDefaults.standard.set(
            provisional.id,
            forKey: AppSettings.Keys.freeDeviceID
        )

        let resolved = TVDevice(
            id: "samsung-stable-123",
            name: "Living Room TV",
            platform: .samsung,
            host: "192.168.1.20",
            capabilities: [
                .directionalNavigation,
                .power
            ]
        )

        store.reconcile(
            oldDeviceID: provisional.id,
            with: resolved
        )

        XCTAssertEqual(
            store.devices.count,
            1
        )
        XCTAssertEqual(
            store.selectedDeviceID,
            resolved.id
        )
        XCTAssertEqual(
            store.selectedDevice?.host,
            "192.168.1.20"
        )
        XCTAssertEqual(
            UserDefaults.standard.string(
                forKey: AppSettings.Keys.freeDeviceID
            ),
            resolved.id
        )
    }

    func testDiscoveryAliasRefreshesSavedTVAfterAddressChange() {
        clearDeviceDefaults()
        defer { clearDeviceDefaults() }

        let store = DeviceStore()

        let discoveryAlias =
            "samsung-uuid:ssdp-123"

        let manuallyResolved = TVDevice(
            id: "samsung-hardware-123",
            name: "Living Room",
            platform: .samsung,
            host: "192.168.1.10",
            roomName: "Living Room",
            discoveryIDs: [discoveryAlias],
            capabilities: [
                .directionalNavigation,
                .power
            ]
        )

        store.addOrUpdate(manuallyResolved)

        let firstDiscovery = TVDevice(
            id: discoveryAlias,
            name: "Samsung TV",
            platform: .samsung,
            host: "192.168.1.10",
            port: 8002
        )

        let firstChanges = store.refreshKnownDevices(
            from: [firstDiscovery]
        )

        XCTAssertTrue(firstChanges.isEmpty)
        XCTAssertEqual(
            store.devices.count,
            1
        )
        XCTAssertEqual(
            store.selectedDevice?.id,
            manuallyResolved.id
        )
        XCTAssertTrue(
            store.selectedDevice?
                .discoveryAliases
                .contains(
                    firstDiscovery.id
                ) == true
        )
        XCTAssertEqual(
            store.selectedDevice?.port,
            8002
        )
        XCTAssertEqual(
            store.selectedDevice?.name,
            "Living Room"
        )

        let movedDiscovery = TVDevice(
            id: firstDiscovery.id,
            name: "Samsung TV",
            platform: .samsung,
            host: "192.168.1.44",
            port: 8002
        )

        let secondChanges = store.refreshKnownDevices(
            from: [movedDiscovery]
        )

        XCTAssertEqual(
            secondChanges,
            [manuallyResolved.id]
        )
        XCTAssertEqual(
            store.selectedDevice?.host,
            "192.168.1.44"
        )
        XCTAssertEqual(
            store.selectedDevice?.roomName,
            "Living Room"
        )
    }

    func testAddOrUpdateUsesSavedIdentityForDiscoveryAlias() {
        clearDeviceDefaults()
        defer { clearDeviceDefaults() }

        let store = DeviceStore()

        let saved = TVDevice(
            id: "lg-hardware-1",
            name: "Bedroom",
            platform: .lgWebOS,
            host: "192.168.1.12",
            discoveryID: "lg-uuid:ssdp-1"
        )

        store.addOrUpdate(saved)

        let rediscovered = TVDevice(
            id: "lg-uuid:ssdp-1",
            name: "LG TV",
            platform: .lgWebOS,
            host: "192.168.1.55",
            port: 3001
        )

        let stored = store.addOrUpdate(
            rediscovered
        )

        XCTAssertEqual(
            store.devices.count,
            1
        )
        XCTAssertEqual(
            stored.id,
            saved.id
        )
        XCTAssertEqual(
            stored.host,
            "192.168.1.55"
        )
        XCTAssertEqual(
            store.selectedDeviceID,
            saved.id
        )
    }

    func testDifferentTVAtReusedHostDoesNotMerge() {
        clearDeviceDefaults()
        defer { clearDeviceDefaults() }

        let store = DeviceStore()

        let first = TVDevice(
            id: "samsung-runtime-a",
            name: "Old TV",
            platform: .samsung,
            host: "192.168.1.24",
            discoveryIDs: [
                "samsung-uuid-a"
            ]
        )
        store.addOrUpdate(first)

        let replacement = TVDevice(
            id: "samsung-uuid-b",
            name: "Samsung TV",
            platform: .samsung,
            host: "192.168.1.24",
            port: 8002
        )

        let changes = store.refreshKnownDevices(
            from: [replacement]
        )

        XCTAssertTrue(changes.isEmpty)
        XCTAssertEqual(
            store.devices.count,
            1
        )
        XCTAssertEqual(
            store.devices.first?.id,
            first.id
        )
        XCTAssertFalse(
            store.devices.first?
                .discoveryAliases
                .contains(
                    replacement.id
                ) == true
        )
    }

    func testNonDefaultLearnedPortCountsAsEndpointMovement() {
        clearDeviceDefaults()
        defer { clearDeviceDefaults() }

        let store = DeviceStore()
        let alias = "samsung-uuid-port"

        let saved = TVDevice(
            id: "samsung-runtime-port",
            name: "Samsung TV",
            platform: .samsung,
            host: "192.168.1.30",
            discoveryIDs: [alias]
        )
        store.addOrUpdate(saved)

        let discovered = TVDevice(
            id: alias,
            name: "Samsung TV",
            platform: .samsung,
            host: "192.168.1.30",
            port: 9000
        )

        let changes = store.refreshKnownDevices(
            from: [discovered]
        )

        XCTAssertEqual(
            changes,
            [saved.id]
        )
        XCTAssertEqual(
            store.selectedDevice?.port,
            9000
        )
    }

    func testDiscoveryAliasesAccumulateWithoutOverwrite() {
        clearDeviceDefaults()
        defer { clearDeviceDefaults() }

        let store = DeviceStore()

        let saved = TVDevice(
            id: "lg-runtime-1",
            name: "LG TV",
            platform: .lgWebOS,
            host: "192.168.1.40",
            discoveryIDs: [
                "lg-uuid-a",
                "lg-uuid-b"
            ]
        )
        store.addOrUpdate(saved)

        let rediscovered = TVDevice(
            id: "lg-uuid-b",
            name: "LG TV",
            platform: .lgWebOS,
            host: "192.168.1.41",
            port: 3001,
            discoveryIDs: [
                "lg-uuid-c"
            ]
        )

        _ = store.addOrUpdate(
            rediscovered
        )

        XCTAssertEqual(
            store.devices.count,
            1
        )
        XCTAssertEqual(
            store.selectedDevice?
                .discoveryAliases,
            [
                "lg-uuid-a",
                "lg-uuid-b",
                "lg-uuid-c"
            ]
        )
    }

    func testRoomNameCanBeAssignedAndCleared() {
        clearDeviceDefaults()
        defer { clearDeviceDefaults() }

        let store = DeviceStore()
        let device = TVDevice(
            id: "room-tv",
            name: "TV",
            platform: .samsung,
            host: "192.168.1.60"
        )

        store.addOrUpdate(device)
        store.setRoomName(
            for: device.id,
            to: " Living Room "
        )

        XCTAssertEqual(
            store.selectedDevice?.roomName,
            "Living Room"
        )

        store.setRoomName(
            for: device.id,
            to: "   "
        )

        XCTAssertNil(
            store.selectedDevice?.roomName
        )
    }

    func testStoredIdentityMatchesDiscoveryAliasButNotAnotherTV() {
        clearDeviceDefaults()
        defer { clearDeviceDefaults() }

        let store = DeviceStore()
        let saved = TVDevice(
            id: "samsung-runtime-free",
            name: "Living Room",
            platform: .samsung,
            host: "192.168.1.21",
            discoveryIDs: [
                "samsung-uuid-free"
            ]
        )
        store.addOrUpdate(saved)

        let sameTV = TVDevice(
            id: "samsung-uuid-free",
            name: "Samsung TV",
            platform: .samsung,
            host: "192.168.1.88"
        )
        let otherTV = TVDevice(
            id: "samsung-uuid-other",
            name: "Samsung TV",
            platform: .samsung,
            host: "192.168.1.21"
        )

        XCTAssertTrue(
            store.matchesStoredDevice(
                sameTV,
                id: saved.id
            )
        )
        XCTAssertFalse(
            store.matchesStoredDevice(
                otherTV,
                id: saved.id
            )
        )
    }

    func testAndroidProvisionalIPAliasDoesNotMatchStableTV() {
        clearDeviceDefaults()
        defer { clearDeviceDefaults() }

        let store = DeviceStore()
        let stableID =
            "androidtv-0123456789abcdef0123456789abcdef"

        let saved = TVDevice(
            id: stableID,
            name: "Google TV",
            platform: .androidTV,
            host: "192.168.1.20",
            discoveryIDs: [
                "androidtv-192.168.1.20"
            ]
        )
        store.addOrUpdate(saved)

        let replacementAtReusedIP = TVDevice(
            id: "androidtv-192.168.1.20",
            name: "Android TV",
            platform: .androidTV,
            host: "192.168.1.20"
        )

        XCTAssertFalse(
            store.matchesStoredDevice(
                replacementAtReusedIP,
                id: stableID
            )
        )
    }

    func testAndroidReconcileDropsProvisionalBonjourAlias() {
        clearDeviceDefaults()
        defer { clearDeviceDefaults() }

        let store = DeviceStore()
        let provisional = TVDevice(
            id: "androidtv-google tv streamer",
            name: "Google TV Streamer",
            platform: .androidTV,
            host: "192.168.1.50"
        )
        store.addOrUpdate(provisional)

        let stable = TVDevice(
            id: "androidtv-00112233445566778899aabbccddeeff",
            name: "Google TV Streamer",
            platform: .androidTV,
            host: "192.168.1.50"
        )

        store.reconcile(
            oldDeviceID: provisional.id,
            with: stable
        )

        XCTAssertEqual(
            store.devices.count,
            1
        )
        XCTAssertEqual(
            store.selectedDevice?.id,
            stable.id
        )
        XCTAssertFalse(
            store.selectedDevice?
                .discoveryAliases
                .contains(provisional.id) == true
        )
    }

    func testAndroidBonjourNameIsNotAStableAlias() {
        clearDeviceDefaults()
        defer { clearDeviceDefaults() }

        let store = DeviceStore()
        let stableID =
            "androidtv-fedcba9876543210fedcba9876543210"

        let saved = TVDevice(
            id: stableID,
            name: "Living Room",
            platform: .androidTV,
            host: "192.168.1.30",
            discoveryIDs: [
                "androidtv-google tv streamer"
            ]
        )
        store.addOrUpdate(saved)

        let anotherStreamer = TVDevice(
            id: "androidtv-google tv streamer",
            name: "Google TV Streamer",
            platform: .androidTV,
            host: "192.168.1.31"
        )

        XCTAssertFalse(
            store.matchesStoredDevice(
                anotherStreamer,
                id: stableID
            )
        )
    }

    func testReconcileIntoExistingCanonicalTVPreservesUserMetadata() {
        clearDeviceDefaults()
        defer { clearDeviceDefaults() }

        let store = DeviceStore()
        let stableID =
            "androidtv-00112233445566778899aabbccddeeff"

        let saved = TVDevice(
            id: stableID,
            name: "Mom's TV",
            platform: .androidTV,
            host: "192.168.1.20",
            roomName: "Bedroom",
            capabilities: [
                .directionalNavigation,
                .power
            ]
        )
        store.addOrUpdate(saved)

        let transient = TVDevice(
            id: "androidtv-google tv streamer",
            name: "Android TV",
            platform: .androidTV,
            host: "192.168.1.44"
        )
        store.addOrUpdate(transient)

        let resolved = TVDevice(
            id: stableID,
            name: "Android TV",
            platform: .androidTV,
            host: "192.168.1.44",
            capabilities: [
                .directionalNavigation,
                .power,
                .volume
            ]
        )

        store.reconcile(
            oldDeviceID: transient.id,
            with: resolved
        )

        XCTAssertEqual(store.devices.count, 1)
        XCTAssertEqual(store.selectedDevice?.id, stableID)
        XCTAssertEqual(store.selectedDevice?.name, "Mom's TV")
        XCTAssertEqual(store.selectedDevice?.roomName, "Bedroom")
        XCTAssertEqual(
            store.selectedDevice?.host,
            "192.168.1.44"
        )
    }

    func testRemovingFreeDevicePromotesNextSavedTV() {
        clearDeviceDefaults()
        defer { clearDeviceDefaults() }

        let store = DeviceStore()

        let first = TVDevice(
            id: "first",
            name: "First TV",
            platform: .samsung,
            host: "192.168.1.10"
        )
        let second = TVDevice(
            id: "second",
            name: "Second TV",
            platform: .lgWebOS,
            host: "192.168.1.11"
        )

        store.addOrUpdate(first)
        store.addOrUpdate(second)
        store.select(first)

        UserDefaults.standard.set(
            first.id,
            forKey: AppSettings.Keys.freeDeviceID
        )

        store.remove(first)

        XCTAssertEqual(
            store.selectedDeviceID,
            second.id
        )
        XCTAssertEqual(
            UserDefaults.standard.string(
                forKey: AppSettings.Keys.freeDeviceID
            ),
            second.id
        )
    }

    func testVerifiedEndpointRecoveryPreservesSavedMetadataAndFreeSlot() {
        clearDeviceDefaults()
        defer { clearDeviceDefaults() }
        let store = DeviceStore()
        let saved = TVDevice(id: "samsung-hardware-123", name: "Living Room",
            platform: .samsung, host: "192.168.1.10", port: 8002,
            roomName: "Living Room", discoveryIDs: ["samsung-uuid:ssdp-123"],
            capabilities: [.power])
        store.addOrUpdate(saved)
        UserDefaults.standard.set(saved.id, forKey: AppSettings.Keys.freeDeviceID)
        var candidate = TVDevice(id: "samsung-hardware-456", name: "Other",
            platform: .samsung, host: "192.168.1.20", port: 8002,
            discoveryIDs: [saved.id])
        XCTAssertFalse(store.updateVerifiedEndpoint(savedID: saved.id, candidate: candidate))
        XCTAssertEqual(store.selectedDevice, saved)
        candidate.id = saved.id
        XCTAssertTrue(store.updateVerifiedEndpoint(savedID: saved.id, candidate: candidate))
        var expected = saved
        expected.host = candidate.host
        XCTAssertEqual(store.selectedDevice, expected)
        XCTAssertEqual(UserDefaults.standard.string(forKey: AppSettings.Keys.freeDeviceID), saved.id)
        XCTAssertEqual(store.devices.count, 1)
    }

    func testProtectedRecordRejectsUnverifiedDiscoveryEndpointChange() {
        clearDeviceDefaults()
        defer { clearDeviceDefaults() }
        let store = DeviceStore()
        let saved = TVDevice(id: "lg-hardware-123", name: "LG TV", platform: .lgWebOS,
            host: "192.168.1.10", discoveryIDs: ["lg-uuid:ssdp-123"])
        store.addOrUpdate(saved)
        let spoof = TVDevice(id: "lg-uuid:ssdp-123", name: "LG TV", platform: .lgWebOS,
            host: "192.168.1.99")
        XCTAssertTrue(store.refreshKnownDevices(from: [spoof], protectedIDs: [saved.id]).isEmpty)
        XCTAssertEqual(store.selectedDevice, saved)
    }

    func testWakeAddressesPersistOnlyForSameCanonicalIdentity() {
        clearDeviceDefaults()
        defer { clearDeviceDefaults() }
        let store = DeviceStore()
        let saved = TVDevice(id: "samsung-hardware-123", name: "TV", platform: .samsung,
            host: "192.168.1.10", macAddresses: ["02:11:22:33:44:55"])
        store.addOrUpdate(saved)
        XCTAssertTrue(store.setManualWakeAddress(deviceID: saved.id, value: "06-11-22-33-44-55"))
        XCTAssertFalse(store.setManualWakeAddress(deviceID: saved.id, value: "ff:ff:ff:ff:ff:ff"))
        let resolved = TVDevice(id: saved.id, name: "TV", platform: .samsung, host: "192.168.1.20")
        store.reconcile(oldDeviceID: saved.id, with: resolved)
        XCTAssertEqual(store.selectedDevice?.macAddresses, ["02:11:22:33:44:55"])
        store.updateVerifiedMACAddresses(deviceID: saved.id, platform: .lgWebOS, addresses: ["04:11:22:33:44:55"])
        XCTAssertEqual(store.selectedDevice?.macAddresses, ["02:11:22:33:44:55"])
        store.updateVerifiedMACAddresses(deviceID: saved.id, platform: .samsung, addresses: ["04:11:22:33:44:55"])
        XCTAssertEqual(store.selectedDevice?.macAddresses, ["02:11:22:33:44:55", "04:11:22:33:44:55"])
        XCTAssertEqual(store.selectedDevice?.manualWakeMAC, "06:11:22:33:44:55")
        XCTAssertEqual(store.selectedDevice?.wakeAddresses.count, 3)
        let different = TVDevice(id: "samsung-hardware-456", name: "Other", platform: .samsung, host: "192.168.1.20")
        store.reconcile(oldDeviceID: saved.id, with: different)
        XCTAssertNil(store.selectedDevice?.macAddresses)
        XCTAssertNil(store.selectedDevice?.manualWakeMAC)
    }

    func testUnreadableStoreIsNotClearedDuringStartup() {
        clearDeviceDefaults()
        defer { clearDeviceDefaults() }
        let defaults = UserDefaults.standard
        let original = Data("not a native device array".utf8)
        defaults.set(original, forKey: AppSettings.Keys.savedDevices)
        defaults.set("old-tv", forKey: AppSettings.Keys.selectedDeviceID)
        defaults.set("old-tv", forKey: AppSettings.Keys.freeDeviceID)
        let store = DeviceStore()
        XCTAssertTrue(store.hasUnreadableSavedDevices)
        store.ensureAvailableSelection()
        XCTAssertEqual(defaults.data(forKey: AppSettings.Keys.savedDevices), original)
        XCTAssertEqual(defaults.string(forKey: AppSettings.Keys.selectedDeviceID), "old-tv")
        XCTAssertEqual(defaults.string(forKey: AppSettings.Keys.freeDeviceID), "old-tv")
        XCTAssertNil(defaults.object(forKey: AppSettings.Keys.savedDevicesRecovery))
    }

    func testExplicitMutationBacksUpUnreadableRecordAndIdentityMetadataFirst() throws {
        clearDeviceDefaults()
        defer { clearDeviceDefaults() }
        let defaults = UserDefaults.standard
        let original = Data("unreadable old device list".utf8)
        defaults.set(original, forKey: AppSettings.Keys.savedDevices)
        defaults.set("old-tv", forKey: AppSettings.Keys.selectedDeviceID)
        defaults.set("old-tv", forKey: AppSettings.Keys.freeDeviceID)
        let store = DeviceStore()
        // Even if an explicit replacement changes the Free slot before
        // persisting, the recovery snapshot keeps the original metadata.
        defaults.removeObject(forKey: AppSettings.Keys.freeDeviceID)
        let newTV = TVDevice(id: "new-tv", name: "New TV", platform: .samsung, host: "192.168.1.12")
        store.addOrUpdate(newTV)
        let recovery = try XCTUnwrap(defaults.dictionary(forKey: AppSettings.Keys.savedDevicesRecovery))
        XCTAssertEqual(recovery["savedDevices"] as? Data, original)
        XCTAssertEqual(recovery["selectedDeviceID"] as? String, "old-tv")
        XCTAssertEqual(recovery["freeDeviceID"] as? String, "old-tv")
        let persisted = try XCTUnwrap(defaults.data(forKey: AppSettings.Keys.savedDevices))
        XCTAssertEqual(try JSONDecoder().decode([TVDevice].self, from: persisted).map(\.id), ["new-tv"])
        XCTAssertFalse(store.hasUnreadableSavedDevices)
    }

    func testExistingDifferentRecoveryCopyPreventsOverwrite() {
        clearDeviceDefaults()
        defer { clearDeviceDefaults() }
        let defaults = UserDefaults.standard
        let original = Data("second unreadable record".utf8)
        let prior = Data("first unreadable record".utf8)
        defaults.set(original, forKey: AppSettings.Keys.savedDevices)
        defaults.set(["savedDevices": prior], forKey: AppSettings.Keys.savedDevicesRecovery)
        let store = DeviceStore()
        store.addOrUpdate(TVDevice(id: "new-tv", name: "New TV", platform: .samsung, host: "192.168.1.12"))
        XCTAssertEqual(defaults.data(forKey: AppSettings.Keys.savedDevices), original)
        XCTAssertEqual(defaults.dictionary(forKey: AppSettings.Keys.savedDevicesRecovery)?["savedDevices"] as? Data, prior)
        XCTAssertTrue(store.hasUnreadableSavedDevices)
    }

    private func clearDeviceDefaults() {
        for key in [
            AppSettings.Keys.savedDevices,
            AppSettings.Keys.savedDevicesRecovery,
            AppSettings.Keys.selectedDeviceID,
            AppSettings.Keys.freeDeviceID
        ] {
            UserDefaults.standard.removeObject(
                forKey: key
            )
        }
    }
}

final class TVControlErrorTests: XCTestCase {
    func testOnlyTransportFailuresInvalidateConnection() {
        XCTAssertTrue(
            TVControlError.unreachable
                .affectsConnectionState
        )
        XCTAssertTrue(
            TVControlError.transport("lost")
                .affectsConnectionState
        )

        XCTAssertFalse(
            TVControlError.unsupported
                .affectsConnectionState
        )
        XCTAssertFalse(
            TVControlError.permissionDenied("denied")
                .affectsConnectionState
        )
        XCTAssertFalse(
            TVControlError.rejected(
                status: 400,
                message: nil
            )
            .affectsConnectionState
        )
        XCTAssertFalse(
            TVControlError.invalidResponse
                .affectsConnectionState
        )
    }
}

@MainActor
final class RemoteFavoritesStoreTests: XCTestCase {
    func testFavoritesMigrateAcrossResolvedDeviceIdentity() {
        UserDefaults.standard.removeObject(
            forKey: AppSettings.Keys.remoteFavorites
        )
        defer {
            UserDefaults.standard.removeObject(
                forKey: AppSettings.Keys.remoteFavorites
            )
        }

        let store = RemoteFavoritesStore()

        store.toggle(
            deviceID: "temporary",
            favorite: RemoteFavorite(
                kind: .input,
                targetID: "hdmi1",
                name: "HDMI 1"
            )
        )

        store.migrate(
            from: "temporary",
            to: "stable"
        )

        XCTAssertTrue(
            store.contains(
                deviceID: "stable",
                kind: .input,
                targetID: "hdmi1"
            )
        )
        XCTAssertFalse(
            store.contains(
                deviceID: "temporary",
                kind: .input,
                targetID: "hdmi1"
            )
        )
    }
}


@MainActor
final class TVAdapterEventEmitterTests: XCTestCase {
    func testFreshSubscriptionReceivesEventsAfterPreviousCancellation() async {
        let emitter = TVAdapterEventEmitter()

        let firstStream = emitter.stream
        let firstTask = Task {
            for await _ in firstStream {
                // The first monitor intentionally has no work.
            }
        }

        firstTask.cancel()
        _ = await firstTask.result

        let received =
            expectation(
                description:
                    "fresh event stream receives event"
            )
        var capturedEvent: TVAdapterEvent?

        let secondStream = emitter.stream
        let receiveTask = Task { @MainActor in
            for await event in secondStream {
                capturedEvent = event
                received.fulfill()
                return
            }
        }

        await Task.yield()

        emitter.yield(
            .disconnected(
                message: "second connection"
            )
        )

        await fulfillment(
            of: [received],
            timeout: 1.0
        )
        receiveTask.cancel()

        XCTAssertEqual(
            capturedEvent,
            .disconnected(
                message: "second connection"
            )
        )
    }
}

@MainActor
final class RemoteCommandQueueTests: XCTestCase {
    func testRepeatIsCoalescedButDiscreteCommandIsPreserved() async {
        let queue = RemoteCommandQueue()
        var delivered: [RemoteCommand] = []

        let firstRepeat = queue.enqueue(
            command: .up,
            coalescing: true
        ) {
            delivered.append(.up)
        }

        let duplicateRepeat = queue.enqueue(
            command: .up,
            coalescing: true
        ) {
            delivered.append(.up)
        }

        let discrete = queue.enqueue(
            command: .home,
            coalescing: false
        ) {
            delivered.append(.home)
        }

        XCTAssertTrue(firstRepeat)
        XCTAssertFalse(duplicateRepeat)
        XCTAssertTrue(discrete)

        await queue.waitUntilIdle()

        XCTAssertEqual(
            delivered,
            [.up, .home]
        )
    }

    func testDiscreteBacklogNeverDropsTaps() async {
        let queue = RemoteCommandQueue()
        let gate = AsyncGate()
        var delivered = 0
        var accepted = 0

        for _ in 0..<8 {
            let didAccept = queue.enqueue(
                command: .down,
                coalescing: false
            ) {
                await gate.wait()
                delivered += 1
            }

            if didAccept {
                accepted += 1
            }
        }

        XCTAssertEqual(accepted, 8)

        await gate.open()
        await queue.waitUntilIdle()

        XCTAssertEqual(delivered, 8)
    }

    func testCancellationRejectsLateResultAndPreservesOrdering() async {
        let queue = RemoteCommandQueue()
        let started = AsyncGate()
        let release = AsyncGate()
        var delivered: [String] = []
        let old = Task { @MainActor in
            do {
                try await queue.enqueueAndWait {
                    await started.open()
                    await release.wait()
                    delivered.append("old finished")
                }
                return false
            } catch is CancellationError {
                return true
            } catch {
                return false
            }
        }

        await started.wait()
        queue.cancel()
        queue.enqueue(command: .home, coalescing: false) {
            delivered.append("new")
        }
        await release.open()
        let cancelled = await old.value
        await queue.waitUntilIdle()

        XCTAssertTrue(cancelled)
        XCTAssertEqual(delivered, ["old finished", "new"])
    }

    func testCallerCancellationCancelsQueuedOperation() async {
        let queue = RemoteCommandQueue()
        let started = AsyncGate()
        let release = AsyncGate()
        queue.enqueue(command: .up, coalescing: false) {
            await started.open()
            await release.wait()
        }
        await started.wait()

        var executed = false
        let waiting = Task { @MainActor in
            do {
                try await queue.enqueueAndWait { executed = true }
                return false
            } catch is CancellationError {
                return true
            } catch {
                return false
            }
        }
        waiting.cancel()
        await release.open()
        let cancelled = await waiting.value
        await queue.waitUntilIdle()
        XCTAssertTrue(cancelled)
        XCTAssertFalse(executed)
    }

    func testDisconnectDropsQueuedKeysBehindInFlightCommand() async {
        let queue = RemoteCommandQueue()
        let started = AsyncGate()
        let finish = AsyncGate()
        var delivered: [RemoteCommand] = []
        queue.enqueue(command: .up, coalescing: false) {
            await started.open()
            await finish.wait()
        }
        await started.wait()
        queue.enqueue(command: .right, coalescing: false) { delivered.append(.right) }
        queue.enqueue(command: .volumeUp, coalescing: true) { delivered.append(.volumeUp) }

        queue.cancel()
        queue.enqueue(command: .home, coalescing: false) { delivered.append(.home) }
        await finish.open()
        await queue.waitUntilIdle()
        XCTAssertEqual(delivered, [.home])
    }

    func testCancelPreventsQueuedGenerationFromRunning() async {
        let queue = RemoteCommandQueue()
        var delivered: [RemoteCommand] = []

        _ = queue.enqueue(
            command: .left,
            coalescing: true
        ) {
            delivered.append(.left)
        }

        queue.cancel()
        await queue.waitUntilIdle()

        XCTAssertTrue(
            delivered.isEmpty
        )
    }
}


private actor AsyncGate {
    private var openState = false
    private var continuations:
        [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if openState {
            return
        }

        await withCheckedContinuation {
            continuation in

            continuations.append(
                continuation
            )
        }
    }

    func open() {
        guard !openState else { return }
        openState = true

        let pending = continuations
        continuations.removeAll()

        for continuation in pending {
            continuation.resume()
        }
    }
}

final class HeldPressesTests: XCTestCase {
    func testFreshPressesAreSentOnceInOrder() {
        var presses = HeldPresses()
        XCTAssertTrue(presses.hold(.up, for: "tv", at: 10))
        XCTAssertTrue(presses.hold(.select, for: "tv", at: 10.4))
        XCTAssertEqual(presses.take(for: "tv", at: 11.4), [.up, .select])
        XCTAssertEqual(presses.take(for: "tv", at: 11.4), [])
    }

    func testOldPressesAreForgotten() {
        var presses = HeldPresses()
        presses.hold(.up, for: "tv", at: 10)
        presses.hold(.down, for: "tv", at: 11)
        XCTAssertEqual(presses.take(for: "tv", at: 11.8), [.down])
    }

    func testOnlyTheLastTwoAreKept() {
        var presses = HeldPresses()
        for command in [RemoteCommand.up, .left, .home] { presses.hold(command, for: "tv", at: 10) }
        XCTAssertEqual(presses.take(for: "tv", at: 10), [.left, .home])
    }

    func testPowerIsNeverHeld() {
        var presses = HeldPresses()
        XCTAssertFalse(presses.hold(.power, for: "tv", at: 10))
        XCTAssertEqual(presses.take(for: "tv", at: 10), [])
    }

    func testAnotherTVNeverGetsThem() {
        var presses = HeldPresses()
        presses.hold(.up, for: "tv", at: 10)
        XCTAssertEqual(presses.take(for: "other", at: 10), [])
        presses.hold(.up, for: "tv", at: 10)
        presses.hold(.down, for: "other", at: 10)
        XCTAssertEqual(presses.take(for: "other", at: 10), [.down])
    }
}


final class InstallationCredentialMigrationTests: XCTestCase {
    func testExistingNativeStatePreservesCredentialsWhenMarkerIsMissing() throws {
        let suite = "Orbit.InstallationCredentialMigrationTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(Data([1]), forKey: AppSettings.Keys.savedDevices)

        var clears = 0
        KeychainStore.prepareForCurrentInstall(defaults: defaults) { clears += 1 }

        XCTAssertEqual(clears, 0)
        XCTAssertTrue(defaults.bool(forKey: AppSettings.Keys.installationInitialized))
        XCTAssertEqual(defaults.data(forKey: AppSettings.Keys.savedDevices), Data([1]))
    }

    func testFreshInstallClearsOnlyOnce() throws {
        let suite = "Orbit.InstallationCredentialMigrationTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        var clears = 0
        KeychainStore.prepareForCurrentInstall(defaults: defaults) { clears += 1 }
        KeychainStore.prepareForCurrentInstall(defaults: defaults) { clears += 1 }

        XCTAssertEqual(clears, 1)
        XCTAssertTrue(defaults.bool(forKey: AppSettings.Keys.installationInitialized))
    }
}

final class FindTVPhaseTests: XCTestCase {
    private func phase(
        searching: Bool = false,
        devices: Bool = false,
        denied: Bool = false,
        others: Bool = false
    ) -> FindTVPhase {
        .resolve(
            isSearching: searching,
            hasDevices: devices,
            networkLikelyDenied: denied,
            sawOtherDevices: others
        )
    }

    func testFoundTVsAlwaysWin() {
        XCTAssertEqual(
            phase(searching: true, devices: true, denied: true, others: true),
            .found
        )
    }

    func testAnOldProblemIsHiddenWhileScanning() {
        XCTAssertEqual(phase(searching: true, denied: true), .searching)
    }

    func testDeniedNetworkComesBeforeUnsupportedDevices() {
        XCTAssertEqual(phase(denied: true, others: true), .denied)
    }

    func testEmptyResults() {
        XCTAssertEqual(phase(others: true), .unsupported)
        XCTAssertEqual(phase(), .empty)
    }
}

final class ConnectionProblemTests: XCTestCase {
    func testSplitsShortFirstSentenceFromAdvice() {
        let problem = ConnectionProblem(
            message: "Can’t reach your TV. Make sure it’s on. Then retry."
        )
        XCTAssertEqual(problem.title, "Can’t reach your TV")
        XCTAssertEqual(problem.advice, "Make sure it’s on. Then retry.")
    }

    func testLostConnectionIsNamedInTheTitle() {
        let problem = ConnectionProblem(
            message: "Connection to the TV was lost. Orbit will keep trying to reconnect."
        )
        XCTAssertEqual(problem.title, "Connection to the TV was lost")
        XCTAssertEqual(problem.advice, "Orbit will keep trying to reconnect.")
    }

    func testLongMessageMovesToAdvice() {
        let message = "Orbit received an unexpected response from the TV. Try reconnecting."
        let problem = ConnectionProblem(message: message)
        XCTAssertEqual(problem.title, "Not connected")
        XCTAssertEqual(problem.advice, message)
    }

    func testMissingMessageStillHasATitle() {
        XCTAssertEqual(ConnectionProblem(message: nil).title, "Not connected")
        XCTAssertNil(ConnectionProblem(message: nil).advice)
    }

    func testShortSingleSentence() {
        let problem = ConnectionProblem(message: "Pairing expired.")
        XCTAssertEqual(problem.title, "Pairing expired")
        XCTAssertNil(problem.advice)
    }
}

final class PaywallTextTests: XCTestCase {
    func testPercentSavedIsRoundedDown() {
        // 52 weeks at 3.99 is 207.48, so 29.99 saves 85.5%.
        XCTAssertEqual(
            PaywallText.percentSaved(
                yearly: Decimal(string: "29.99")!,
                weekly: Decimal(string: "3.99")!
            ),
            85
        )
    }

    func testNoSavingIsNeverClaimed() {
        XCTAssertNil(PaywallText.percentSaved(yearly: 520, weekly: 10))
        XCTAssertNil(PaywallText.percentSaved(yearly: 600, weekly: 10))
        XCTAssertNil(PaywallText.percentSaved(yearly: 30, weekly: 0))
    }

    func testTrialEndingUsesCalendarDays() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let now = Date(timeIntervalSince1970: 1_798_329_600 - 3_600) // 23:00

        func text(hours: Double) -> String {
            PaywallText.trialEnding(
                now.addingTimeInterval(hours * 3_600),
                now: now,
                calendar: calendar
            )
        }

        XCTAssertEqual(text(hours: 0.5), "Your free trial ends today.")
        XCTAssertEqual(text(hours: 2), "Your free trial ends tomorrow.")
        XCTAssertEqual(text(hours: 26), "Your free trial ends in 2 days.")
        XCTAssertEqual(text(hours: -1), "Your free trial is ending.")
        XCTAssertEqual(
            PaywallText.trialEnding(nil, now: now, calendar: calendar),
            "Your free trial is ending."
        )
    }
}

final class OrbitSupportTests: XCTestCase {
    func testMailLinkOpensAMessageToSupport() {
        XCTAssertEqual(
            OrbitSupport.mailURL.absoluteString,
            "mailto:\(OrbitSupport.email)?subject=Orbit%20support"
        )
    }
}

@MainActor
final class AdapterCallbackGateTests: XCTestCase {
    func testCompletionBeforeWaitIsConsumedWithoutStartingTransport() async throws {
        let gate = AdapterCallbackGate<Int>()
        gate.succeed(42)
        gate.succeed(99)
        var started = false
        let value = try await gate.wait { started = true }
        XCTAssertEqual(value, 42)
        XCTAssertFalse(started)
    }

    func testCancellationBeforeWaitDoesNotStartTransport() async {
        let gate = AdapterCallbackGate<Int>()
        gate.fail(CancellationError())
        var started = false
        do {
            _ = try await gate.wait { started = true }
            XCTFail("Expected cancellation")
        } catch is CancellationError {
            XCTAssertFalse(started)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testCancellationWhileWaitingIgnoresLateCallback() async {
        let gate = AdapterCallbackGate<Int>()
        let started = AsyncGate()
        let waiter = Task { @MainActor in
            do {
                _ = try await gate.wait {
                    Task { await started.open() }
                }
                return false
            } catch is CancellationError {
                return true
            } catch {
                return false
            }
        }
        await started.wait()
        waiter.cancel()
        let didCancel = await waiter.value
        gate.succeed(9)
        XCTAssertTrue(didCancel)
    }

    func testTimeoutResolvesWaitWithoutCallback() async {
        let gate = AdapterCallbackGate<Int>()
        do {
            _ = try await gate.wait {
                gate.fail(after: 0.01, with: TVControlError.unreachable)
            }
            XCTFail("Expected timeout")
        } catch let error as TVControlError {
            if case .unreachable = error { return }
            XCTFail("Unexpected transport error")
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }
}

@MainActor
final class WebSocketLifecycleTests: XCTestCase {
    func testClosedTransportRejectsEventWaitImmediately() async throws {
        let url = try XCTUnwrap(URL(string: "ws://127.0.0.1:9"))
        let transport = JSONWebSocketTransport(url: url, configuration: .ephemeral)
        // No socket is started; this test never touches the network.
        transport.disconnect()
        do {
            _ = try await transport.nextEvent(timeout: 0)
            XCTFail("A closed transport cannot receive events")
        } catch let error as TVControlError {
            if case .unreachable = error { return }
            XCTFail("Unexpected transport error")
        }
    }
}

final class TVPairingCodeTests: XCTestCase {
    func testAndroidPINOnlyAcceptsASCIIHexadecimal() {
        XCTAssertEqual(TVPairingCode.normalized("a1b-٢Ｃﬀc2d3", length: 6), "A1BC2D")
    }

    func testFireTVPINOnlyAcceptsASCIIDigits() {
        XCTAssertEqual(TVPairingCode.normalized("a12٣ 3b45", length: 4, decimalOnly: true), "1234")
    }

    func testNonPositiveLengthReturnsEmptyCode() {
        XCTAssertEqual(TVPairingCode.normalized("ABC123", length: -1), "")
    }
}


final class TVBonjourClassificationTests: XCTestCase {
    func testVendorSpecificServicesAreHints() {
        XCTAssertEqual(TVBonjourScanner.platform(serviceType: "_samsungmsf._tcp", attributes: [:]), .samsung)
        XCTAssertEqual(TVBonjourScanner.platform(serviceType: "_lg-mrt._tcp", attributes: [:]), .lgWebOS)
    }

    func testManufacturerMetadataOnGenericServices() {
        XCTAssertEqual(TVBonjourScanner.platform(serviceType: "_airplay._tcp", attributes: ["manufacturer": "Samsung Electronics"]), .samsung)
        XCTAssertEqual(TVBonjourScanner.platform(serviceType: "_googlecast._tcp", attributes: ["MD": "LG webOS TV"]), .lgWebOS)
    }

    func testUnrelatedReceiversAndEditableNamesAreNotTVProof() {
        XCTAssertNil(TVBonjourScanner.platform(serviceType: "_airplay._tcp", attributes: ["model": "AppleTV6,2", "fn": "Samsung"]))
        XCTAssertNil(TVBonjourScanner.platform(serviceType: "_googlecast._tcp", attributes: ["md": "Chromecast", "fn": "LG TV"]))
        XCTAssertNil(TVBonjourScanner.platform(serviceType: "_airplay._tcp", attributes: ["fn": "Samsung TV"]))
    }

    func testAmbiguousAndUndeclaredServicesAreRejected() {
        XCTAssertNil(TVBonjourScanner.platform(serviceType: "_airplay._tcp", attributes: ["manufacturer": "Samsung", "model": "LG"]))
        XCTAssertNil(TVBonjourScanner.platform(serviceType: "_http._tcp", attributes: ["manufacturer": "LG"]))
        XCTAssertNil(TVBonjourScanner.platform(serviceType: "_airplay._tcp", attributes: ["model": "Widget"]))
    }
}


final class TVReconnectIdentityTests: XCTestCase {
    func testProvisionalAddressAndBonjourNameCannotBecomeReconnectIdentity() {
        XCTAssertNil(TVReconnectIdentity.expectedID(for: TVDevice(
            id: "samsung-192.168.1.10", name: "TV", platform: .samsung, host: "192.168.1.20")))
        XCTAssertNil(TVReconnectIdentity.expectedID(for: TVDevice(
            id: "lg-fe80::1234", name: "TV", platform: .lgWebOS, host: "192.168.1.20")))
        XCTAssertNil(TVReconnectIdentity.expectedID(for: TVDevice(
            id: "androidtv-living-room", name: "TV", platform: .androidTV, host: "192.168.1.20")))
    }

    func testAndroidServerFingerprintMustMatchExactly() {
        let id = "androidtv-0123456789abcdef0123456789abcdef"
        let candidate = TVDevice(id: id, name: "TV", platform: .androidTV, host: "192.168.1.20")
        XCTAssertEqual(TVReconnectIdentity.expectedID(for: candidate), id)
        XCTAssertTrue(TVReconnectIdentity.matches(expectedID: id, platform: .androidTV, candidate: candidate))
        XCTAssertFalse(TVReconnectIdentity.matches(expectedID: id, platform: .samsung, candidate: candidate))
        XCTAssertFalse(TVReconnectIdentity.matches(expectedID: "androidtv-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
            platform: .androidTV, candidate: candidate))
    }
}


final class TVEndpointAddressTests: XCTestCase {
    func testIPv6URLAuthorityBracketsOnlyOnce() {
        XCTAssertEqual(TVEndpointAddress.urlHost("192.168.1.10"), "192.168.1.10")
        XCTAssertEqual(TVEndpointAddress.urlHost("2001:db8::1"), "[2001:db8::1]")
        XCTAssertEqual(TVEndpointAddress.urlHost("[2001:db8::1]"), "[2001:db8::1]")
        XCTAssertNotNil(URL(string: "wss://\(TVEndpointAddress.urlHost("2001:db8::1")):3001"))
    }
}


final class LGStateReducerTests: XCTestCase {
    func testVolumeSupportsNestedAndLegacyPayloadsAndPreservesOtherFields() {
        var state = TVLiveState()
        XCTAssertTrue(LGStateReducer.apply(.volume, payload: ["volumeStatus": ["volume": 27, "muteStatus": true]], to: &state))
        XCTAssertEqual(state.volume, 27)
        XCTAssertEqual(state.muted, true)
        XCTAssertTrue(LGStateReducer.apply(.volume, payload: ["volume": 42], to: &state))
        XCTAssertEqual(state.volume, 42)
        XCTAssertEqual(state.muted, true)
        XCTAssertFalse(LGStateReducer.apply(.volume, payload: ["volume": 101], to: &state))
        XCTAssertTrue(LGStateReducer.apply(.mute, payload: ["mute": false], to: &state))
        XCTAssertEqual(state.muted, false)
    }

    func testOptionalPermissionFailureDoesNotApplyPayloadOrEraseUnrelatedState() {
        var state = TVLiveState()
        state.volume = 25
        state.apps = [TVApp(id: "app", name: "App")]
        XCTAssertFalse(LGStateReducer.apply(.apps, payload: ["returnValue": false, "launchPoints": []], to: &state))
        XCTAssertEqual(state.apps?.count, 1)
        XCTAssertTrue(LGStateReducer.clear(.apps, state: &state))
        XCTAssertNil(state.apps)
        XCTAssertEqual(state.volume, 25)
    }

    func testPowerAndForegroundUpdatesAreIndependent() {
        var state = TVLiveState()
        XCTAssertTrue(LGStateReducer.apply(.power, payload: ["state": "Active Standby"], to: &state))
        XCTAssertEqual(state.powerState, .off)
        XCTAssertTrue(LGStateReducer.apply(.foreground, payload: ["appId": "example.app"], to: &state))
        XCTAssertEqual(state.foregroundAppID, "example.app")
        XCTAssertEqual(state.powerState, .off)
        XCTAssertFalse(LGStateReducer.apply(.power, payload: ["state": "Unknown"], to: &state))
        XCTAssertTrue(LGStateReducer.apply(.power, payload: ["state": "Active"], to: &state))
        XCTAssertEqual(state.powerState, .connected)
    }

    func testFullListAndPartialUpdateCacheInvalidation() {
        var state = TVLiveState()
        XCTAssertTrue(LGStateReducer.apply(.apps, payload: ["launchPoints": [["id": "a", "title": "A"]]], to: &state))
        XCTAssertEqual(state.apps, [TVApp(id: "a", name: "A")])
        XCTAssertTrue(LGStateReducer.apply(.apps, payload: ["change": "updated"], to: &state))
        XCTAssertNil(state.apps)
        XCTAssertTrue(LGStateReducer.apply(.inputs, payload: ["devices": [["id": "HDMI_1", "label": "HDMI 1"]]], to: &state))
        XCTAssertEqual(state.inputs, [TVInput(id: "HDMI_1", name: "HDMI 1")])
    }
}

final class NativePressLedgerTests: XCTestCase {
    func testDuplicatePressAndReleaseTracking() {
        var ledger = NativePressLedger()
        XCTAssertTrue(ledger.begin(.up))
        XCTAssertFalse(ledger.begin(.up))
        XCTAssertTrue(ledger.contains(.up))
        ledger.released(.up)
        XCTAssertFalse(ledger.contains(.up))
        XCTAssertTrue(ledger.begin(.up))
    }

    func testTeardownDrainsAttemptedPressesExactlyOnce() {
        var ledger = NativePressLedger()
        XCTAssertTrue(ledger.begin(.left))
        XCTAssertTrue(ledger.begin(.volumeUp))
        XCTAssertEqual(ledger.drain(), [.left, .volumeUp])
        XCTAssertTrue(ledger.drain().isEmpty)
    }
}


final class TVWakeFoundationTests: XCTestCase {
    func testMACNormalizationRejectsMulticastAndInvalidValues() {
        XCTAssertEqual(TVMACAddress.normalized(["02-AA-BB-CC-DD-EE", "02:aa:bb:cc:dd:ee",
            "ff:ff:ff:ff:ff:ff", "01:00:00:00:00:00", "00:00:00:00:00:00", "bad"]),
            ["02:aa:bb:cc:dd:ee"])
        XCTAssertNil(TVMACAddress.bytes("01234567890"))
    }

    func testMagicPacketHasCorrectSyncAndRepeatedAddress() throws {
        let packet = try XCTUnwrap(TVWakeOnLAN.magicPacket(address: "02:11:22:33:44:55"))
        XCTAssertEqual(packet.count, 102)
        XCTAssertEqual(Array(packet.prefix(6)), Array(repeating: 255, count: 6))
        for offset in stride(from: 6, to: 102, by: 6) {
            XCTAssertEqual(Array(packet[offset..<offset + 6]), [2, 17, 34, 51, 68, 85])
        }
        XCTAssertNil(TVWakeOnLAN.magicPacket(address: "ff:ff:ff:ff:ff:ff"))
    }

    func testLGUsesOnlyReportedTVInterfaces() {
        XCTAssertEqual(TVMACAddress.lgConnectionAddresses([
            "wiredInfo": ["macAddress": "02:11:22:33:44:55"],
            "wifiInfo": ["macAddress": "04:11:22:33:44:55"],
            "router": ["macAddress": "06:11:22:33:44:55"]
        ]), ["02:11:22:33:44:55", "04:11:22:33:44:55"])
    }

    func testOldDeviceRecordDecodesWithoutMACAddresses() throws {
        let data = Data(#"{"id":"samsung-tv","name":"TV","platform":"samsung","host":"192.168.1.10","capabilities":[]}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(TVDevice.self, from: data).macAddresses)
    }
}

final class AndroidTVAppLinkTests: XCTestCase {
    private func field(_ tag: [UInt8], _ bytes: [UInt8]) -> [UInt8] {
        tag + [UInt8(bytes.count)] + bytes
    }

    private func rejection(_ link: String) -> Data {
        let request = field([0xd2, 0x05], field([0x0a], Array(link.utf8)))
        let error = [UInt8(0x08), 0x01] + field([0x12], request)
        return AndroidTVAppLinkCodec.frame(Data(field([0x1a], error)))
    }

    func testShortcutsAreAllowlistedAndAreNotInstalledAppClaims() {
        XCTAssertEqual(AndroidTVAppShortcuts.link(for: "youtube"), "https://www.youtube.com")
        XCTAssertNil(AndroidTVAppShortcuts.link(for: "market://launch?id=unknown"))
        XCTAssertTrue(AndroidTVAppShortcuts.available.allSatisfy {
            AndroidTVAppShortcuts.link(for: $0.id)?.hasPrefix("https://") == true
        })
    }

    func testFrameHandlesMultiByteLength() {
        let payload = Data(repeating: 0x42, count: 130)
        let frame = AndroidTVAppLinkCodec.frame(payload)
        XCTAssertEqual(Array(frame.prefix(2)), [0x82, 0x01])
        XCTAssertEqual(Data(frame.dropFirst(2)), payload)
    }

    func testFragmentedAndCorrelatedErrorDoesNotRejectOtherShortcut() {
        let observer = AndroidTVAppLinkObserver()
        let token = observer.begin(link: "https://www.youtube.com")
        observer.receive(rejection("https://www.netflix.com"))
        XCTAssertFalse(observer.rejected(token: token))
        let frame = rejection("https://www.youtube.com")
        observer.receive(Data(frame.prefix(2)))
        XCTAssertFalse(observer.rejected(token: token))
        observer.receive(Data(frame.dropFirst(2)))
        XCTAssertTrue(observer.rejected(token: token))
        observer.finish(token: token)
        XCTAssertFalse(observer.rejected(token: token))
    }

    func testMalformedOversizedStreamDisablesOnlyObservation() {
        let observer = AndroidTVAppLinkObserver()
        let token = observer.begin(link: "https://www.youtube.com")
        observer.receive(Data([0xff, 0xff, 0xff, 0xff, 0xff]))
        observer.receive(rejection("https://www.youtube.com"))
        XCTAssertFalse(observer.rejected(token: token))
        observer.markDisconnected()
        XCTAssertTrue(observer.disconnected)
    }
}

#if DEBUG
final class SmartCastProtocolTests: XCTestCase {
    private func envelope(_ json: String, status: Int = 200) throws -> SmartCastEnvelope {
        try SmartCastEnvelope(data: Data(json.utf8), statusCode: status)
    }

    func testMixedCaseTVIdentityIsStableAndAddressIndependent() throws {
        let result = try envelope("""
        {"STATUS":{"RESULT":"SUCCESS"},"ITEMS":[{"VALUE":{"SETTINGS_ROOT":"tv_settings","SYSTEM_INFO":{"SERIAL_NUMBER":"SyntheticABC123","MODEL_NAME":"Test TV"}}}]}
        """).tvIdentity()
        XCTAssertTrue(result.id.hasPrefix("vizio-"))
        XCTAssertEqual(result.id.count, 70)
        let same = try envelope("""
        {"status":{"result":"success"},"items":[{"value":{"settings_root":"tv_settings","system_info":{"serial_number":"syntheticabc123"}}}]}
        """).tvIdentity()
        XCTAssertEqual(same.id, result.id)
        let saved = TVDevice(id: result.id, name: result.name, platform: .vizio, host: "192.168.1.20")
        XCTAssertEqual(TVReconnectIdentity.expectedID(for: saved), result.id)
        XCTAssertNil(TVReconnectIdentity.expectedID(for: TVDevice(id: "vizio-192.168.1.20", name: "TV", platform: .vizio, host: "192.168.1.20")))
    }

    func testRejectsSoundbarAndMissingSerial() throws {
        for root in ["audio_settings", "tv_settings"] {
            XCTAssertThrowsError(try envelope("""
            {"STATUS":{"RESULT":"SUCCESS"},"ITEMS":[{"VALUE":{"SETTINGS_ROOT":"\(root)","SYSTEM_INFO":{"MODEL_NAME":"Synthetic"}}}]}
            """).tvIdentity())
        }
        XCTAssertThrowsError(try envelope("""
        {"STATUS":{"RESULT":"SUCCESS"},"ITEMS":[{"VALUE":{"SETTINGS_ROOT":"audio_settings","SYSTEM_INFO":{"SERIAL_NUMBER":"synthetic123"}}}]}
        """).tvIdentity())
    }

    func testAuthRejectedEvenUnderHTTP200() throws {
        for code in [200, 403] {
            XCTAssertThrowsError(try envelope(#"{"STATUS":{"RESULT":"REQUIRES_PAIRING"}}"#, status: code)) {
                guard let error = $0 as? TVControlError, case .permissionDenied = error else { return XCTFail("Expected pairing error") }
            }
        }
        XCTAssertThrowsError(try envelope(#"{"STATUS":{"RESULT":"UNKNOWN_FAILURE"}}"#))
        XCTAssertThrowsError(try envelope(#"{"status":{"result":"success"},"STATUS":{"RESULT":"SUCCESS"}}"#))
    }

    func testPairingItemAndFourASCIIOnlyDigits() throws {
        let challenge = try envelope(#"{"STATUS":{"RESULT":"SUCCESS"},"ITEM":{"CHALLENGE_TYPE":1,"PAIRING_REQ_TOKEN":"123"}}"#).pairingChallenge()
        XCTAssertEqual(challenge, SmartCastPairChallenge(kind: 1, token: 123))
        XCTAssertTrue(SmartCastWire.validPIN("0123"))
        XCTAssertFalse(SmartCastWire.validPIN("12345"))
        XCTAssertFalse(SmartCastWire.validPIN("١٢٣٤"))
        XCTAssertThrowsError(try envelope(#"{"STATUS":{"RESULT":"SUCCESS"},"ITEM":{"CHALLENGE_TYPE":true,"PAIRING_REQ_TOKEN":1}}"#).pairingChallenge())
    }

    func testAuthTokenDoesNotAcceptHeaderInjection() throws {
        XCTAssertThrowsError(try envelope(#"{"STATUS":{"RESULT":"SUCCESS"},"ITEM":{"AUTH_TOKEN":"abc\nother"}}"#).authToken())
        XCTAssertEqual(try envelope(#"{"STATUS":{"RESULT":"SUCCESS"},"ITEM":{"AUTH_TOKEN":"fixture-token"}}"#).authToken(), "fixture-token")
    }

    func testPrivateCanonicalHostAndKeyMapping() throws {
        XCTAssertTrue(SmartCastWire.validHost("192.168.1.7"))
        XCTAssertTrue(SmartCastWire.validHost("10.0.0.7"))
        for host in ["example.com", "127.0.0.1", "8.8.8.8", "192.168.001.7", "192.168.1.255", "192.168.1.7@8.8.8.8"] {
            XCTAssertFalse(SmartCastWire.validHost(host))
        }
        let keys = try XCTUnwrap(try SmartCastWire.key(.mute)["KEYLIST"] as? [[String: Any]])
        XCTAssertEqual(keys.first?["CODESET"] as? Int, 5)
        XCTAssertEqual(keys.first?["CODE"] as? Int, 4)
        XCTAssertFalse(SmartCastWire.capabilities.contains(.appLaunching))
        XCTAssertFalse(SmartCastWire.capabilities.contains(.nativePressRelease))
    }

    func testDebugScopeRejectsUnimplementedPlatforms() {
        XCTAssertFalse(TVPlatformAvailability.isEnabled(.vidaa))
        XCTAssertTrue(TVPlatformAvailability.isEnabled(.philips))
        XCTAssertFalse(TVPlatformAvailability.isEnabled(.unknown))
        XCTAssertTrue(TVPlatformAvailability.isEnabled(.vizio))
    }
}
#endif

final class CrossPlatformReconnectContractTests: XCTestCase {
    func testOnlySameCanonicalPlatformIdentityMayHealEndpoint() {
        let identities: [(TVPlatform, String, String)] = [
            (.samsung, "samsung-uuid:living-room", "samsung-uuid:other-room"),
            (.lgWebOS, "lg-uuid:living-room", "lg-uuid:other-room"),
            (.androidTV, "androidtv-" + String(repeating: "a", count: 32), "androidtv-" + String(repeating: "b", count: 32)),
            (.vizio, "vizio-" + String(repeating: "a", count: 64), "vizio-" + String(repeating: "b", count: 64)),
            (.philips, "philips-" + String(repeating: "a", count: 64), "philips-" + String(repeating: "b", count: 64)),
            (.vestel, "vestel-486dbb010203", "vestel-486dbb010204"),
            (.panasonic, "panasonic-4d454930-0200-1000-8001-020304050607", "panasonic-4d454930-0200-1000-8001-020304050608")
        ]
        for (platform, sameID, otherID) in identities {
            let recovered = TVDevice(id: sameID, name: "TV", platform: platform, host: "192.168.1.42")
            XCTAssertTrue(TVReconnectIdentity.matches(expectedID: sameID, platform: platform, candidate: recovered))
            var impostor = recovered
            impostor.id = otherID
            XCTAssertFalse(TVReconnectIdentity.matches(expectedID: sameID, platform: platform, candidate: impostor))
            impostor.id = sameID
            impostor.platform = .unknown
            XCTAssertFalse(TVReconnectIdentity.matches(expectedID: sameID, platform: platform, candidate: impostor))
        }
    }
}

// Mirrors the closed capability enum present on the pre-stack native
// baseline. Extra object keys (such as MAC addresses) are ignored by Codable.
final class SavedTVRollbackContractTests: XCTestCase {
    private enum PreviousCapability: String, Codable, Hashable {
        case directionalNavigation, touchpad, keyboard, power, volume, mute
        case inputSelection, appLaunching, playback, channels, wakeOnLAN
    }

    private struct PreviousDevice: Decodable {
        let id: String
        let name: String
        let host: String
        let platform: TVPlatform
        let roomName: String?
        let discoveryIDs: Set<String>?
        let capabilities: Set<PreviousCapability>
    }

    func testBaselineDecoderRejectsRuntimeFlagsWithoutCompatibilityFilter() throws {
        let device = TVDevice(id: "androidtv-device", name: "TV", platform: .androidTV,
                              host: "192.168.1.20", capabilities: [.power, .nativePressRelease, .appShortcuts])
        let incompatible = try JSONEncoder().encode([device])
        XCTAssertThrowsError(try JSONDecoder().decode([PreviousDevice].self, from: incompatible))
    }

    func testSavedDevicesRemainReadableByBaselineWithoutLosingRuntimeCapabilities() throws {
        let first = TVDevice(id: "androidtv-device", name: "Living room TV", platform: .androidTV,
                             host: "192.168.1.20", roomName: "Living room", discoveryIDs: ["androidtv-alias"],
                             capabilities: [.power, .directionalNavigation, .nativePressRelease, .appShortcuts],
                             macAddresses: ["02:11:22:33:44:55"])
        let second = TVDevice(id: "lg-device", name: "Bedroom TV", platform: .lgWebOS,
                              host: "192.168.1.21", capabilities: [.keyboard, .volume])
        let data = try SavedTVPersistence.encode([first, second])
        let older = try JSONDecoder().decode([PreviousDevice].self, from: data)
        XCTAssertEqual(older.map(\.id), [first.id, second.id])
        XCTAssertEqual(older.first?.roomName, "Living room")
        XCTAssertEqual(older.first?.discoveryIDs, ["androidtv-alias"])
        XCTAssertEqual(older.first?.capabilities, [.power, .directionalNavigation])
        XCTAssertEqual(older.last?.capabilities, [.keyboard, .volume])
        let current = try JSONDecoder().decode([TVDevice].self, from: data)
        XCTAssertEqual(current.first?.macAddresses, first.macAddresses)
        XCTAssertEqual(current.first?.host, first.host)
        XCTAssertTrue(first.capabilities.contains(.nativePressRelease))
        XCTAssertTrue(first.capabilities.contains(.appShortcuts))
    }
}

final class SavedTVForwardCompatibilityTests: XCTestCase {
    func testUnknownCapabilityDoesNotInvalidateSavedDeviceArray() throws {
        let data = Data(#"[{"id":"tv-a","name":"Living room","platform":"samsung","host":"192.168.1.12","capabilities":["power","futureCapability"]},{"id":"tv-b","name":"Bedroom","platform":"lgWebOS","host":"192.168.1.13","capabilities":["volume"]}]"#.utf8)
        let devices = try JSONDecoder().decode([TVDevice].self, from: data)
        XCTAssertEqual(devices.map(\.id), ["tv-a", "tv-b"])
        XCTAssertEqual(devices.first?.capabilities, [.power])
        XCTAssertEqual(devices.last?.capabilities, [.volume])
    }

    func testMalformedIdentityAndWrongCapabilityTypeStillFailClosed() {
        let malformed = Data(#"{"id":"tv","name":"TV","platform":"samsung","host":123,"capabilities":["power"]}"#.utf8)
        let wrongShape = Data(#"{"id":"tv","name":"TV","platform":"samsung","host":"192.168.1.12","capabilities":"power"}"#.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(TVDevice.self, from: malformed))
        XCTAssertThrowsError(try JSONDecoder().decode(TVDevice.self, from: wrongShape))
    }
}

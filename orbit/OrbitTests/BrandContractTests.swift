import XCTest
@testable import Orbit

/// What every brand has to do right, whatever its TV or the network does.
/// The adapters are the real ones; only the TVs are pretend.
@MainActor
final class BrandContractTests: XCTestCase {
    private static let brands: [TVPlatform] = [.samsung, .lgWebOS, .vizio, .philips, .panasonic, .vestel]
    private var saved: [(TVPlatform, String)] = []

    override func setUp() async throws { PretendChannel.all = [] }
    override func tearDown() async throws {
        for (platform, id) in saved { PairingCredentialStore.remove(platform: platform, deviceID: id) }
        Self.brands.forEach { PretendHome.shared.put(nil, at: host($0)) }
    }

    private func host(_ brand: TVPlatform) -> String { "192.168.80.\(10 + Self.brands.firstIndex(of: brand)!)" }

    /// Runs a check for every brand at once, so waiting costs its time once.
    private func everyBrand(_ check: @escaping @MainActor (TVPlatform) async throws -> Void) async {
        await withTaskGroup(of: Void.self) { group in
            for brand in Self.brands {
                group.addTask { @MainActor in
                    do { try await check(brand) } catch { XCTFail("\(brand): \(error)") }
                }
            }
        }
    }

    private func newTV(_ brand: TVPlatform, serial: String = "0a1b2c3d4e5f") -> PretendSet {
        let tv = PretendSet(brand, serial: serial)
        PretendHome.shared.put(tv, at: host(brand))
        return tv
    }

    /// Connects the way a customer does, including the code where one is shown.
    private func join(_ remote: TVControlling) async throws {
        let info = try await remote.connect()
        if case .pin = info.pairingRequirement { try await remote.pair(using: .pin("1234")) }
    }

    /// Sets a TV up once and returns its proven identity.
    private func setUpOnce(_ brand: TVPlatform) async throws -> String {
        let remote = PretendHome.adapter(brand, host: host(brand))
        try await join(remote)
        let id = remote.device.id
        saved.append((brand, id))
        XCTAssertEqual(TVReconnectIdentity.expectedID(for: remote.device), id, "\(brand) has no proven identity")
        await remote.disconnect()
        return id
    }

    private func problem(_ work: @MainActor () async throws -> Void) async -> Error? {
        do { try await work(); return nil } catch { return error }
    }

    // MARK: Whose TV is it?

    func testAnotherTVAtTheSavedAddressGetsNoPressNoKeyAndNoPairing() async {
        await everyBrand { [self] brand in
            let mine = newTV(brand)
            let id = try await setUpOnce(brand)
            let neighbours = newTV(brand, serial: "ffeeddccbbaa")

            let remote = PretendHome.adapter(brand, host: host(brand), expecting: id)
            let failure = await problem { try await self.join(remote) }
            guard case .otherDevice = failure as? TVControlError else {
                return XCTFail("\(brand) said \(String(describing: failure))")
            }
            let press = await problem { try await remote.send(.volumeUp) }
            XCTAssertNotNil(press, "\(brand)")
            await remote.disconnect()
            XCTAssertEqual(neighbours.presses, [], "\(brand)")
            XCTAssertEqual(neighbours.keysSeen, [], "\(brand) showed another TV its key")
            XCTAssertEqual(neighbours.timesAsked, 0, "\(brand) paired by itself")

            // The right TV is back, and still knows Orbit.
            PretendHome.shared.put(mine, at: host(brand))
            let again = PretendHome.adapter(brand, host: host(brand), expecting: id)
            let info = try await again.connect()
            XCTAssertEqual(info.pairingRequirement, .none, "\(brand)")
            XCTAssertEqual(mine.timesAsked, mine.pairs ? 1 : 0, "\(brand)")
            await again.disconnect()
        }
    }

    /// These brands have no permanent connection that would break when
    /// another TV gets the address, so Orbit has to look again.
    func testAnotherTVThatTakesTheAddressLaterGetsNoPress() async {
        await everyBrand { [self] brand in
            guard [.philips, .panasonic, .vestel].contains(brand) else { return }
            var time: TimeInterval = 1000
            let mine = newTV(brand)
            let remote = PretendHome.adapter(brand, host: host(brand), now: { time })
            try await join(remote)
            try await remote.send(.volumeUp)
            XCTAssertEqual(mine.presses.count, 1, "\(brand)")

            time += 3600
            let neighbours = newTV(brand, serial: "ffeeddccbbaa")
            let failure = await problem { try await remote.send(.volumeUp) }
            guard case .otherDevice = failure as? TVControlError else {
                return XCTFail("\(brand) said \(String(describing: failure))")
            }
            XCTAssertEqual(neighbours.presses, [], "\(brand)")
        }
    }

    /// One unreadable answer says nothing about who is there.
    func testOneGarbledAnswerDoesNotEndTheRemote() async {
        await everyBrand { [self] brand in
            guard [.philips, .panasonic, .vestel].contains(brand) else { return }
            var time: TimeInterval = 1000
            let tv = newTV(brand)
            let remote = PretendHome.adapter(brand, host: host(brand), now: { time })
            try await join(remote)
            time += 3600
            tv.fault = .garbage
            let failure = await problem { try await remote.send(.volumeUp) }
            if case .otherDevice = failure as? TVControlError { XCTFail("\(brand) blames another device") }
            XCTAssertEqual(tv.presses.count, 0, "\(brand)")
            tv.fault = nil
            try await remote.send(.volumeUp)
            XCTAssertEqual(tv.presses.count, 1, "\(brand)")
        }
    }

    /// The router gives the TV a new address, and its old one to a neighbour's
    /// TV of the same brand. The customer notices nothing.
    func testAMovedTVIsFoundAgainWithItsPairingNameAndRoom() async throws {
        let keys = [
            AppSettings.Keys.savedDevices, AppSettings.Keys.selectedDeviceID, AppSettings.Keys.freeDeviceID,
            AppSettings.Keys.lastConnectedAt, AppSettings.Keys.lastReachedTV, AppSettings.Keys.pairedHistoryIDs
        ]
        defer { keys.forEach(UserDefaults.standard.removeObject) }
        for brand in Self.brands {
            keys.forEach(UserDefaults.standard.removeObject)
            let old = host(brand), new = "192.168.81.5"
            let mine = newTV(brand)
            let id = try await setUpOnce(brand)

            let model = AppModel.offline()
            model.makeAdapter = { PretendHome.adapter($0.platform, host: $0.host, expecting: $1) }
            model.findMoved = { _, expected in
                try? await PretendHome.adapter(brand, host: new, expecting: expected).identified()
            }
            let device = TVDevice(id: id, name: "TV", platform: brand, host: old)
            model.deviceStore.addOrUpdate(device)
            model.deviceStore.rename(device, to: "Grandma’s TV")
            model.deviceStore.setRoomName(for: id, to: "Kitchen")
            model.markConnected(id)

            let neighbours = PretendSet(brand, serial: "ffeeddccbbaa")
            PretendHome.shared.put(neighbours, at: old)
            PretendHome.shared.put(mine, at: new)
            model.connect()
            for _ in 0..<600 where model.connectionState != .connected { try await Task.sleep(nanoseconds: 5_000_000) }
            XCTAssertEqual(model.connectionState, .connected, "\(brand)")
            model.send(.volumeUp)
            for _ in 0..<200 where mine.presses.isEmpty { try await Task.sleep(nanoseconds: 5_000_000) }

            XCTAssertEqual(mine.presses.count, 1, "\(brand)")
            XCTAssertEqual(neighbours.presses + neighbours.keysSeen, [], "\(brand)")
            XCTAssertEqual(mine.timesAsked, mine.pairs ? 1 : 0, "\(brand) had to be paired again")
            XCTAssertEqual(model.deviceStore.devices.count, 1, "\(brand)")
            let saved = try XCTUnwrap(model.deviceStore.devices.first)
            XCTAssertEqual([saved.id, saved.host, saved.name, saved.roomName ?? ""], [id, new, "Grandma’s TV", "Kitchen"], "\(brand)")
            model.forget(saved)
            PretendHome.shared.put(nil, at: new)
        }
    }

    // MARK: Faults

    func testNoFaultWhileConnectingCostsThePairing() async {
        await everyBrand { [self] brand in
            let tv = newTV(brand)
            let id = try await setUpOnce(brand)
            for fault in TVFault.allCases {
                tv.fault = fault
                let remote = PretendHome.adapter(brand, host: host(brand), expecting: id)
                let started = Date.now
                let failure = await problem { _ = try await remote.connect() }
                let name = "\(brand), \(fault)"
                XCTAssertNotNil(failure, name)
                XCTAssertTrue(failure is TVControlError, "\(name) shows the user a system error: \(String(describing: failure))")
                XCTAssertLessThan(Date.now.timeIntervalSince(started), 10, name)
                if case .otherDevice = failure as? TVControlError { XCTFail("\(name) blames another device") }
                await remote.disconnect()
                tv.fault = nil

                let again = PretendHome.adapter(brand, host: host(brand), expecting: id)
                let info = try await again.connect()
                XCTAssertEqual(info.pairingRequirement, .none, name)
                await again.disconnect()
            }
            XCTAssertEqual(tv.presses, [], "\(brand)")
            XCTAssertEqual(tv.timesAsked, tv.pairs ? 1 : 0, "\(brand) had to be paired again")
        }
    }

    func testAPressThatGoesWrongIsNeverSentTwiceOrLater() async {
        await everyBrand { [self] brand in
            let tv = newTV(brand)
            let id = try await setUpOnce(brand)
            for fault in TVFault.allCases {
                let remote = PretendHome.adapter(brand, host: host(brand), expecting: id)
                try await join(remote)
                let before = tv.presses.count
                tv.faultyPresses = fault
                let failure = await problem { try await remote.send(.volumeUp) }
                if let failure { XCTAssertTrue(failure is TVControlError, "\(brand), \(fault): \(failure)") }
                if case .otherDevice = failure as? TVControlError { XCTFail("\(brand), \(fault) blames another device") }
                XCTAssertLessThanOrEqual(tv.presses.count, before + 1, "\(brand), \(fault)")
                tv.faultyPresses = nil
                await remote.disconnect()

                let missed = tv.presses.count
                let again = PretendHome.adapter(brand, host: host(brand), expecting: id)
                try await join(again)
                XCTAssertEqual(tv.presses.count, missed, "\(brand), \(fault) came back after reconnecting")
                try await again.send(.volumeDown)
                XCTAssertEqual(tv.presses.count, missed + 1, "\(brand), \(fault)")
                await again.disconnect()
            }
        }
    }

    // MARK: Leaving

    func testNothingIsSentOnceOrbitLeft() async {
        await everyBrand { [self] brand in
            let tv = newTV(brand)
            _ = try await setUpOnce(brand)
            let remote = PretendHome.adapter(brand, host: host(brand))
            try await join(remote)
            tv.isHanging = true
            let waiting = Task { try await remote.send(.volumeUp) }
            try await Task.sleep(nanoseconds: 30_000_000)
            await remote.disconnect()
            tv.isHanging = false
            _ = await waiting.result
            let count = tv.presses.count
            let late = await problem { try await remote.send(.volumeDown) }
            XCTAssertNotNil(late, "\(brand)")
            XCTAssertEqual(tv.presses.count, count, "\(brand)")
        }
        XCTAssertEqual(PretendChannel.openCount, 0)
    }

    func testGivingUpOnAFrozenTVIsImmediate() async {
        await everyBrand { [self] brand in
            let tv = newTV(brand)
            let id = try await setUpOnce(brand)
            tv.isHanging = true
            let remote = PretendHome.adapter(brand, host: host(brand), expecting: id)
            let connecting = Task { _ = try await remote.connect() }
            try await Task.sleep(nanoseconds: 50_000_000)
            let started = Date.now
            connecting.cancel()
            let failure = await problem { try await connecting.value }
            XCTAssertTrue(failure is CancellationError, "\(brand): \(String(describing: failure))")
            XCTAssertLessThan(Date.now.timeIntervalSince(started), 0.5, "\(brand)")
            await remote.disconnect()
        }
        XCTAssertEqual(PretendChannel.openCount, 0)
    }

    func testAFrozenTVIsGivenUpOnByItself() async {
        await everyBrand { [self] brand in
            let tv = newTV(brand)
            let id = try await setUpOnce(brand)
            tv.isHanging = true
            let remote = PretendHome.adapter(brand, host: host(brand), expecting: id)
            let started = Date.now
            let failure = await problem { _ = try await remote.connect() }
            XCTAssertTrue(failure is TVControlError, "\(brand): \(String(describing: failure))")
            XCTAssertLessThan(Date.now.timeIntervalSince(started), 12, "\(brand)")
            await remote.disconnect()
        }
    }

    // MARK: Permission

    func testOnlyTheTVItselfEndsAPairing() async {
        await everyBrand { [self] brand in
            let tv = newTV(brand)
            guard tv.pairs else { return }
            let id = try await setUpOnce(brand)
            tv.forgetEveryPhone()
            let remote = PretendHome.adapter(brand, host: host(brand), expecting: id)
            let failure = await problem { _ = try await remote.connect() }
            guard case .permissionDenied = failure as? TVControlError else {
                return XCTFail("\(brand) said \(String(describing: failure))")
            }
            await remote.disconnect()
            XCTAssertEqual(tv.timesAsked, 1, "\(brand) asked the viewer again without being told to")

            // The customer taps Reconnect: a new pairing, and it lasts.
            let again = PretendHome.adapter(brand, host: host(brand), expecting: id)
            try await join(again)
            try await again.send(.volumeUp)
            XCTAssertEqual(tv.presses.count, 1, "\(brand)")
            await again.disconnect()
        }
    }

    // MARK: Many times over

    func testManyConnectionsLeaveNothingBehind() async {
        await everyBrand { [self] brand in
            _ = newTV(brand)
            let id = try await setUpOnce(brand)
            var leftovers: [() -> AnyObject?] = []
            for _ in 0..<25 {
                let remote = PretendHome.adapter(brand, host: host(brand), expecting: id)
                try await join(remote)
                try await remote.send(.up)
                await remote.disconnect()
                leftovers.append { [weak remote] in remote }
            }
            for _ in 0..<200 where leftovers.contains(where: { $0() != nil }) { try await Task.sleep(nanoseconds: 5_000_000) }
            XCTAssertEqual(leftovers.filter { $0() != nil }.count, 0, "\(brand) keeps old connections")
        }
        XCTAssertEqual(PretendChannel.openCount, 0)
    }
}

@MainActor
private extension TVControlling {
    /// Asks the TV who it is, as a search does.
    func identified() async throws -> TVDevice? {
        switch self {
        case let tv as SamsungTizenAdapter: return try await tv.identify()
        case let tv as LGWebOSAdapter: return try await tv.identify()
        case let tv as VizioSmartCastAdapter: return try await tv.identify()
        case let tv as PhilipsJointSpaceV1Adapter: return try await tv.identify()
        case let tv as PanasonicVieraAdapter: return try await tv.identify()
        case let tv as VestelTVAdapter: return try await tv.identify()
        default: return nil
        }
    }
}

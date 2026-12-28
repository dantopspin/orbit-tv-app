import CryptoKit
import Network
import Security
import XCTest
@testable import Orbit

@MainActor
final class AndroidBoxTests: XCTestCase {
    private var box: FakeAndroidBox!
    private var adapters: [AndroidTVAdapter] = []

    override func tearDown() async throws {
        for adapter in adapters {
            PairingCredentialStore.remove(platform: .androidTV, deviceID: adapter.device.id)
            await adapter.disconnect()
        }
        adapters = []
        box?.stop()
        box = nil
    }

    private func start(_ change: (inout FakeAndroidBox.Habits) -> Void = { _ in }) async throws {
        var habits = FakeAndroidBox.Habits()
        change(&habits)
        box = try FakeAndroidBox(habits)
        try await box.start()
    }

    private func makeAdapter(
        id: String = "box", expecting: String? = nil, silence: TimeInterval = 16, write: AndroidTVLink.Writer? = nil
    ) -> AndroidTVAdapter {
        var ports = AndroidTVPorts(remote: box.remotePort, pairing: box.pairingPort)
        if let write { (ports.write, ports.writeLimit) = (write, 0.2) }
        let adapter = AndroidTVAdapter(
            device: TVDevice(id: id, name: "Box", platform: .androidTV, host: "127.0.0.1"),
            expectedIdentity: expecting,
            ports: ports,
            silence: silence
        )
        adapters.append(adapter)
        return adapter
    }

    private func eventually(_ what: String, _ condition: () -> Bool) async throws {
        for _ in 0..<1000 where !condition() { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(condition(), what)
    }

    private func isPaired(_ id: String) -> Bool {
        (try? PairingCredentialStore.load([String: Double].self, platform: .androidTV, deviceID: id)) != nil
    }

    /// Goes from a phone the box has never seen to a working button.
    private func pairAndPress() async throws {
        let adapter = makeAdapter()
        let info = try await adapter.connect()
        guard case .pin = info.pairingRequirement else { return XCTFail("Expected a code, got \(info)") }
        try await adapter.pair(using: .pin(box.code))
        try await adapter.send(.up)
        try await eventually("The box never saw the button") { box.keysPressed == 1 }
        XCTAssertEqual(box.pairingsStarted, 1)
    }

    private func connectAndPress() async throws {
        let info = try await makeAdapter().connect()
        XCTAssertEqual(info.state, .connected)
        try await adapters[0].send(.home)
        try await eventually("The box never saw the button") { box.keysPressed == 1 }
        XCTAssertEqual(box.pairingsStarted, 0)
    }

    // MARK: A phone the box doesn't know

    func testNewPhoneIsRefusedLateAndGetsACode() async throws {
        try await start()
        try await pairAndPress()
    }

    func testNewPhoneIsRefusedDuringTheHandshakeAndGetsACode() async throws {
        try await start { $0.usesOlderTLS = true }
        try await pairAndPress()
    }

    func testBoxThatHangsUpOnStrangersGetsACode() async throws {
        try await start { $0.hangsUpOnStrangers = true }
        try await pairAndPress()
    }

    /// The X96Q PRO of December 2026: on, but both of its ports are closed.
    func testABoxWithAStoppedRemoteServiceIsNamedAndNeverAsksForACode() async throws {
        try await start()
        box.stop()
        try await Task.sleep(nanoseconds: 200_000_000)
        let adapter = makeAdapter()

        do {
            let info = try await adapter.connect()
            XCTFail("Nothing is listening, but got \(info)")
        } catch TVControlError.transport(let message) {
            XCTAssertTrue(message.hasPrefix("No remote service."), message)
        }

        XCTAssertFalse(isPaired("box"))
        XCTAssertEqual(box.pairingsStarted, 0)
    }

    func testPairingRepliesMayArriveInOnePiece() async throws {
        try await start { $0.sendsWholeReplies = true }
        try await pairAndPress()
    }

    func testWrongCodeShowsANewOneThatWorks() async throws {
        try await start()
        let adapter = makeAdapter()
        _ = try await adapter.connect()
        let wrong = box.code.hasPrefix("00") ? "111234" : "001234"

        do {
            try await adapter.pair(using: .pin(wrong))
            XCTFail("A wrong code was accepted")
        } catch TVControlError.permissionDenied(let message) {
            XCTAssertTrue(message.contains("new code"), message)
        }

        XCTAssertFalse(box.habits.isPaired)
        try await adapter.pair(using: .pin(box.code))
        try await adapter.send(.up)
        try await eventually("The box never saw the button") { box.keysPressed == 1 }
    }

    func testNoPairingServiceFailsInsteadOfAskingForACode() async throws {
        try await start { $0.hangsUpOnStrangers = true; $0.allowsPairing = false }
        do {
            let info = try await makeAdapter().connect()
            XCTFail("Expected a failure, got \(info)")
        } catch is TVControlError {}
    }

    // MARK: A phone the box knows

    func testKnownPhoneConnectsWithoutACodeAndIsRemembered() async throws {
        try await start { $0.isPaired = true }
        try await connectAndPress()
        XCTAssertTrue(isPaired(adapters[0].device.id))
    }

    func testBoxMayLeaveOutItsMaker() async throws {
        try await start { $0.isPaired = true; $0.namesItsMaker = false }
        try await connectAndPress()
    }

    func testBoxMayNotReportVolumeOrApp() async throws {
        try await start { $0.isPaired = true; $0.reportsVolume = false; $0.reportsApp = false }
        try await connectAndPress()
    }

    func testBoxMayNeverSayThatItStarted() async throws {
        try await start {
            $0.isPaired = true; $0.reportsPower = false; $0.reportsVolume = false; $0.reportsApp = false
        }
        try await connectAndPress()
    }

    func testConnectionAnswersPings() async throws {
        try await start { $0.isPaired = true }
        try await connectAndPress()
        box.ping(7)
        box.ping(66)
        try await eventually("Orbit didn't answer") { box.pongs == 2 }
    }

    func testLostConnectionIsReported() async throws {
        try await start { $0.isPaired = true }
        try await connectAndPress()
        let events = adapters[0].events
        box.dropConnections()
        for await event in events {
            guard case .disconnected = event else { continue }
            return
        }
        XCTFail("The loss was never reported")
    }

    /// Wi-Fi can vanish without a goodbye. Pings that stop are the only sign.
    func testSilenceAfterPingsIsALostConnection() async throws {
        try await start { $0.isPaired = true }
        let adapter = makeAdapter(silence: 0.4)
        _ = try await adapter.connect()
        // Without pings, silence means nothing.
        try await Task.sleep(nanoseconds: 700_000_000)
        try await adapter.send(.up)
        try await eventually("The box never saw the button") { box.keysPressed == 1 }

        let events = adapter.events
        box.ping(1)
        for await event in events {
            guard case .disconnected = event else { continue }
            return
        }
        XCTFail("The loss was never reported")
    }

    // MARK: Presses that can't arrive

    private func failure(_ work: () async throws -> Void) async -> TVControlError? {
        do { try await work(); return nil } catch { return error as? TVControlError }
    }

    func testNothingCountsAsSentOnceTheConnectionIsGone() async throws {
        try await start { $0.isPaired = true }
        try await connectAndPress()
        let adapter = adapters[0], events = adapter.events
        var losses = 0
        let counting = Task { @MainActor in
            for await event in events { if case .disconnected = event { losses += 1 } }
        }
        box.dropConnections()
        try await eventually("The loss was never reported") { losses == 1 }

        let results = [
            await failure { try await adapter.send(.up) },
            await failure { try await adapter.send(text: "hello") },
            await failure { try await adapter.launch(app: AndroidTVAppShortcuts.available[0]) },
            await failure { try await adapter.select(input: TVInput(id: "hdmi1", name: "HDMI 1")) },
            await failure { try await adapter.beginPress(.down) }
        ]
        for (index, result) in results.enumerated() {
            XCTAssertEqual(result?.affectsConnectionState, true, "Number \(index) counted as sent")
        }
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(losses, 1)
        counting.cancel()

        // A new connection brings none of it back.
        let again = makeAdapter(id: adapter.device.id)
        _ = try await again.connect()
        try await again.send(.up)
        try await eventually("The new press is missing") { box.keysPressed >= 2 }
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(box.keysPressed, 2)
        XCTAssertEqual(box.appsAsked, 0)
        XCTAssertEqual(box.typed.count, 0)
    }

    /// What the phone's network does with the next messages.
    private final class Wire {
        enum Trouble { case breaks, neverFinishes }
        var trouble: Trouble?
        private(set) var stuck = 0

        @MainActor func write(_ connection: NWConnection, _ data: Data, _ done: @escaping @Sendable (NWError?) -> Void) {
            switch trouble {
            case nil: connection.send(content: data, completion: .contentProcessed(done))
            case .breaks: DispatchQueue.main.async { done(.posix(.EPIPE)) }
            case .neverFinishes: stuck += 1
            }
        }
    }

    func testAPressThatBreaksOnTheWayFailsOnceAndIsNotRepeated() async throws {
        try await start { $0.isPaired = true }
        for trouble in [Wire.Trouble.breaks, .neverFinishes] {
            let wire = Wire(), adapter = makeAdapter(write: { wire.write($0, $1, $2) })
            _ = try await adapter.connect()
            let events = adapter.events, before = box.keysPressed
            var losses = 0
            let counting = Task { @MainActor in
                for await event in events { if case .disconnected = event { losses += 1 } }
            }
            wire.trouble = trouble
            let first = await failure { try await adapter.send(.power) }
            XCTAssertEqual(first?.affectsConnectionState, true, "\(trouble)")
            let second = await failure { try await adapter.send(.up) }
            XCTAssertEqual(second?.affectsConnectionState, true, "\(trouble)")
            try await eventually("\(trouble) was never reported") { losses == 1 }
            wire.trouble = nil
            _ = try await adapter.connect()
            try await adapter.send(.home)
            try await eventually("The new press is missing") { box.keysPressed > before }
            try await Task.sleep(nanoseconds: 50_000_000)
            XCTAssertEqual(box.keysPressed, before + 1, "\(trouble)")
            XCTAssertEqual(losses, 1, "\(trouble)")
            counting.cancel()
        }
    }

    /// The box has the press, and then the connection ends.
    func testALossRightAfterAPressReportsBothTruthfully() async throws {
        try await start { $0.isPaired = true }
        let adapter = makeAdapter()
        _ = try await adapter.connect()
        let events = adapter.events
        try await adapter.send(.up)
        try await eventually("The box never saw the button") { box.keysPressed == 1 }
        box.dropConnections()
        for await event in events { if case .disconnected = event { break } }
        let next = await failure { try await adapter.send(.up) }
        XCTAssertEqual(next?.affectsConnectionState, true)
        XCTAssertEqual(box.keysPressed, 1)
    }

    func testLeavingWhileAPressIsStuckEndsItAtOnce() async throws {
        try await start { $0.isPaired = true }
        let wire = Wire(), adapter = makeAdapter(write: { wire.write($0, $1, $2) })
        _ = try await adapter.connect()
        wire.trouble = .neverFinishes
        let press = Task { @MainActor in await self.failure { try await adapter.send(.up) } }
        try await eventually("The press never started") { wire.stuck == 1 }
        let started = Date.now
        await adapter.disconnect()
        let result = await press.value
        XCTAssertNotNil(result)
        XCTAssertLessThan(Date.now.timeIntervalSince(started), 0.15)
        XCTAssertEqual(box.keysPressed, 0)
    }

    /// A widget or the Watch: the kept connection died, and then a press fails.
    func testAShortcutNeverSaysDoneForAPressThatDidNotLeave() async throws {
        try await start { $0.isPaired = true }
        let device = TVDevice(id: "box", name: "Box", platform: .androidTV, host: "127.0.0.1")
        let session = TVShortcutSession(timeout: 5, settle: 0), wire = Wire()
        func press() async throws {
            try await session.run(.press(.mute, times: 1), on: device, staysConnected: { true }) {
                makeAdapter(write: { wire.write($0, $1, $2) })
            }
        }
        try await press()
        try await eventually("The first press") { box.keysPressed == 1 }
        box.dropConnections()
        try await eventually("Never noticed") { !adapters[0].isOpen }
        try await press()
        try await eventually("The second press") { box.keysPressed == 2 }

        wire.trouble = .breaks
        do {
            try await press()
            XCTFail("Said done")
        } catch {
            XCTAssertEqual(error as? TVShortcutError, .unreachable("Box"))
        }
        wire.trouble = nil
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(box.keysPressed, 2)
        XCTAssertEqual(adapters.count, 2)
    }

    // MARK: Held buttons

    func testAHoldEndsOnceAndOnlyOnTheConnectionItBeganOn() async throws {
        try await start { $0.isPaired = true }
        let down: [UInt8] = [20, 1], up: [UInt8] = [20, 2]
        let wire = Wire(), adapter = makeAdapter(write: { wire.write($0, $1, $2) })

        _ = try await adapter.connect()
        try await adapter.beginPress(.down)
        try await adapter.beginPress(.down)
        try await adapter.endPress(.down)
        try await adapter.endPress(.down)
        try await eventually("Never let go") { box.keys == [down, up] }

        // Leaving lets go by itself.
        try await adapter.beginPress(.down)
        await adapter.disconnect()
        try await adapter.endPress(.down)
        try await eventually("Leaving didn't let go") { box.keys == [down, up, down, up] }

        // Lost while held, a start that failed, and a release that failed.
        for step in 0..<3 {
            _ = try await adapter.connect()
            let before = box.keys
            if step == 1 { wire.trouble = .breaks }
            let begin = await failure { try await adapter.beginPress(.down) }
            XCTAssertEqual(begin != nil, step == 1)
            if step != 1 { try await eventually("Never held") { box.keys == before + [down] } }
            if step == 0 {
                let events = adapter.events
                box.dropConnections()
                for await event in events { if case .disconnected = event { break } }
            }
            if step == 2 { wire.trouble = .breaks }
            let end = await failure { try await adapter.endPress(.down) }
            XCTAssertEqual(end?.affectsConnectionState, true, "\(step) counted as let go")
            wire.trouble = nil

            // The next connection gets neither the hold nor its end.
            let after = box.keys
            _ = try await adapter.connect()
            try await adapter.endPress(.down)
            try await adapter.send(.up)
            try await eventually("\(step): no new press") { box.keys.count > after.count }
            XCTAssertEqual(box.keys, after + [[19, 3]], "\(step)")
        }
    }

    // MARK: Another address

    /// Box A gets a new address, and box B the old one. Both announce
    /// themselves, along with old and wrong announcements.
    func testABoxThatMovedIsFoundByItsKeyAndTheOtherOneIsLeftAlone() async throws {
        let keys = [
            AppSettings.Keys.savedDevices, AppSettings.Keys.selectedDeviceID, AppSettings.Keys.freeDeviceID,
            AppSettings.Keys.lastConnectedAt, AppSettings.Keys.lastReachedTV, AppSettings.Keys.pairedHistoryIDs
        ]
        for knowsOrbit in [false, true] {
            keys.forEach(UserDefaults.standard.removeObject)
            defer { keys.forEach(UserDefaults.standard.removeObject) }
            let old = "192.168.90.10", new = "192.168.90.20", third = "192.168.90.30"
            box = try FakeAndroidBox()
            try await box.start()
            let other = try FakeAndroidBox(.init(isPaired: knowsOrbit), isAnotherBox: true)
            try await other.start()
            defer { other.stop(); box.stop() }

            // Paired once, with a code, at the old address.
            func ports(_ box: FakeAndroidBox) -> AndroidTVPorts {
                AndroidTVPorts(host: "127.0.0.1", remote: box.remotePort, pairing: box.pairingPort)
            }
            let first = AndroidTVAdapter(
                device: TVDevice(id: "androidtv-\(old)", name: "Box", platform: .androidTV, host: old), ports: ports(box)
            )
            adapters.append(first)
            _ = try await first.connect()
            try await first.pair(using: .pin(box.code))
            await first.disconnect()
            let id = first.device.id
            XCTAssertTrue(isPaired(id))

            // Now A is at the new address, and B at the old one and a third.
            let nowhere = AndroidTVPorts(host: "127.0.0.1", remote: 1, pairing: 1)
            let places = [old: ports(other), third: ports(other), new: ports(box)]
            let where_: @Sendable (String) -> AndroidTVPorts = { places[$0] ?? nowhere }
            let model = AppModel.offline()
            var made: [AndroidTVAdapter] = []
            model.makeAdapter = { device, expected in
                let adapter = AndroidTVAdapter(device: device, expectedIdentity: expected, ports: where_(device.host))
                made.append(adapter)
                return adapter
            }
            var searches = 0
            model.findMoved = { saved, expected in
                searches += 1
                let announced = AsyncStream<TVDevice> { stream in
                    func say(_ name: String, _ host: String) {
                        stream.yield(TVDevice(id: "androidtv-\(name)", name: name, platform: .androidTV, host: host))
                    }
                    say("Box", old)                      // A's old announcement
                    say("Grandma’s TV", third)           // B with A's name
                    say("Box", "192.168.90.99")          // nobody
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                        say("Renamed", new); say("Renamed", new)
                        stream.finish()
                    }
                }
                return await TVReconnectDiscovery.findAndroidTV(saved: saved, expectedID: expected, announced: announced, ports: where_)
            }
            model.deviceStore.addOrUpdate(TVDevice(id: id, name: "Box", platform: .androidTV, host: old))
            model.deviceStore.rename(try XCTUnwrap(model.deviceStore.devices.first), to: "Grandma’s TV")
            model.deviceStore.setRoomName(for: id, to: "Kitchen")
            UserDefaults.standard.set(id, forKey: AppSettings.Keys.freeDeviceID)
            model.markConnected(id)
            let pairings = box.pairingsStarted, otherPairings = other.pairingsStarted

            let started = Date.now
            model.connect()
            try await eventually("Never found again") { model.connectionState == .connected }
            print("SPEED Android TV found at its new address: \(Int(Date.now.timeIntervalSince(started) * 1000)) ms")
            XCTAssertTrue(model.send(.up))
            try await eventually("The press is missing") { box.keysPressed == 1 }

            XCTAssertEqual(other.keysPressed, 0)
            XCTAssertEqual(other.pairingsStarted, otherPairings, "Another box showed a code")
            XCTAssertEqual(box.pairingsStarted, pairings, "Paired a second time")
            XCTAssertTrue(isPaired(id))
            XCTAssertEqual(searches, 1)
            let saved = model.deviceStore.devices
            XCTAssertEqual(saved.map { [$0.id, $0.host, $0.name, $0.roomName ?? ""] }, [[id, new, "Grandma’s TV", "Kitchen"]])
            XCTAssertFalse(model.purchases.isPremium)
            XCTAssertEqual(UserDefaults.standard.string(forKey: AppSettings.Keys.freeDeviceID), id)

            for adapter in made { await adapter.disconnect() }
            model.forget(saved[0])
            PairingCredentialStore.remove(platform: .androidTV, deviceID: id)
        }
    }

    /// The search is still running when the customer picks another TV.
    func testASearchThatEndsLateChangesNothing() async throws {
        let keys = [AppSettings.Keys.savedDevices, AppSettings.Keys.selectedDeviceID, AppSettings.Keys.freeDeviceID,
                    AppSettings.Keys.lastConnectedAt, AppSettings.Keys.lastReachedTV, AppSettings.Keys.pairedHistoryIDs]
        keys.forEach(UserDefaults.standard.removeObject)
        defer { keys.forEach(UserDefaults.standard.removeObject) }
        let id = "androidtv-" + String(repeating: "a", count: 32)
        let mine = TVDevice(id: id, name: "Mine", platform: .androidTV, host: "192.168.90.10")
        let next = TVDevice(id: "samsung-next", name: "Next", platform: .samsung, host: "192.168.90.11")
        let model = AppModel.offline(owned: { [OwnedPurchase(productID: "orbit.lifetime")] })
        await model.purchases.refreshEntitlements()
        model.makeAdapter = { device, _ in
            let tv = PretendTV(device)
            if device.id == id { tv.connectError = TVControlError.otherDevice }
            return tv
        }
        var found: CheckedContinuation<TVDevice?, Never>?
        model.findMoved = { _, _ in await withCheckedContinuation { found = $0 } }
        model.deviceStore.addOrUpdate(next)
        model.deviceStore.addOrUpdate(mine)
        model.deviceStore.select(mine)
        model.connect()
        try await eventually("Never searched") { found != nil }
        model.activate(next)
        try await eventually("Never changed") { model.connectionState == .connected }
        var moved = mine
        moved.host = "192.168.90.20"
        found?.resume(returning: moved)
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(model.currentDevice?.id, next.id)
        XCTAssertEqual(model.deviceStore.devices.first { $0.id == id }?.host, mine.host)
        model.deviceStore.devices.forEach(model.forget)
    }

    // MARK: Voice

    func testSpokenWordsReachTheBox() async throws {
        try await start { $0.isPaired = true }
        let adapter = makeAdapter()
        _ = try await adapter.connect()
        let voice = try await adapter.startVoice()
        do {
            _ = try await adapter.startVoice()
            XCTFail("Two questions at once")
        } catch {}
        voice.send(Data(count: 9_000))
        voice.send(Data(count: 500))
        voice.finish()
        try await eventually("The box didn't hear everything") { box.voice == [30, 31, 31, 32] }
    }

    func testABoxThatListensTooLateIsToldToStop() async throws {
        try await start { $0.isPaired = true; $0.hears = false }
        let adapter = makeAdapter()
        _ = try await adapter.connect()
        do {
            _ = try await adapter.startVoice()
            XCTFail("Nobody was listening")
        } catch TVControlError.rejected {}
        box.startListening()
        try await eventually("The box was left listening") { box.voice == [32] }
    }

    // MARK: What the box reports

    func testVolumeMuteAndPowerAreReported() async throws {
        try await start { $0.isPaired = true }
        let adapter = makeAdapter()
        _ = try await adapter.connect()
        try await eventually("No volume") { adapter.liveState.volume == 10 }
        XCTAssertEqual(adapter.liveState.muted, false)
        XCTAssertEqual(adapter.liveState.powerState, .connected)

        box.say([0x92, 0x03, 0x04, 0x30, 0x64, 0x40, 0x01])
        try await eventually("Zero and muted") { adapter.liveState.volume == 0 && adapter.liveState.muted == true }
        box.say([0xc2, 0x02, 0x00])
        try await eventually("Never went off") { adapter.liveState.powerState == .off }
        box.say([0xc2, 0x02, 0x02, 0x08, 0x01])
        try await eventually("Never came back") { adapter.liveState.powerState == .connected }

        await adapter.disconnect()
        XCTAssertEqual(adapter.liveState, TVLiveState())
    }

    /// Some boxes never say that they are on. They must not be called off.
    func testABoxThatOnlyEverSaysOffIsNotBelieved() async throws {
        try await start { $0.isPaired = true; $0.reportsPower = false; $0.reportsVolume = false }
        let adapter = makeAdapter()
        _ = try await adapter.connect()
        box.say([0xc2, 0x02, 0x00])
        box.say([0x92, 0x03, 0x02, 0x38, 0x05])
        box.ping(1)
        try await eventually("No answer") { box.pongs == 1 }
        XCTAssertNil(adapter.liveState.powerState)
        XCTAssertNil(adapter.liveState.volume, "Without a highest level there is no volume")
    }

    // MARK: Typing and apps

    func testTypingCarriesTheOpenTextFieldsCounters() async throws {
        try await start { $0.isPaired = true }
        let info = try await makeAdapter().connect()
        XCTAssertTrue(info.capabilities.contains(.keyboard))
        box.openTextField(app: 7, field: 9)
        box.ping(1)
        try await eventually("Orbit didn't read the text field") { box.pongs == 1 }

        try await adapters[0].send(text: "hé😀")
        try await eventually("The box never got the text") { box.typed.count == 1 }
        // "hé😀" is 7 bytes, and 4 of the units Android counts.
        var expected: [UInt8] = [0xaa, 0x01, 23, 0x08, 7, 0x10, 9, 0x1a, 17, 0x08, 1, 0x12, 13]
        expected += [0x08, 4, 0x10, 4, 0x1a, 7]
        expected += Array("hé😀".utf8)
        XCTAssertEqual(box.typed.first, expected)
    }

    func testBoxThatCannotTakeTextOffersNoKeyboard() async throws {
        try await start { $0.isPaired = true; $0.takesText = false }
        let info = try await makeAdapter().connect()
        XCTAssertFalse(info.capabilities.contains(.keyboard))
        do {
            try await adapters[0].send(text: "a")
            XCTFail("Text was sent to a box that can't take it")
        } catch TVControlError.unsupported {}
    }

    func testButtonsWorkWhileAnAppOpens() async throws {
        try await start { $0.isPaired = true }
        let adapter = makeAdapter()
        _ = try await adapter.connect()
        let apps = try await adapter.apps()
        let app = try XCTUnwrap(apps.first)

        let started = ContinuousClock.now
        try await adapter.launch(app: app)
        try await adapter.send(.volumeUp)
        XCTAssertLessThan(started.duration(to: .now), .milliseconds(300))
        try await eventually("The button waited for the app") { box.keysPressed == 1 && box.appsAsked == 1 }
        try await adapter.confirmLaunch()
    }

    func testRefusedAppIsStillReported() async throws {
        try await start { $0.isPaired = true; $0.refusesApps = true }
        let adapter = makeAdapter()
        _ = try await adapter.connect()
        try await adapter.launch(app: TVApp(id: "netflix", name: "Netflix"))
        do {
            try await adapter.confirmLaunch()
            XCTFail("A refused app was reported as opened")
        } catch TVControlError.rejected {}
    }

    // MARK: A saved TV

    /// Saves the box the way the app does: by connecting to it once.
    private func save() async throws -> String {
        let adapter = makeAdapter()
        _ = try await adapter.connect()
        await adapter.disconnect()
        return adapter.device.id
    }

    func testSavedBoxThatForgotOrbitAsksToPairAgain() async throws {
        try await start { $0.isPaired = true }
        let id = try await save()
        box.habits.isPaired = false

        do {
            _ = try await makeAdapter(id: id, expecting: id).connect()
            XCTFail("A box that forgot Orbit connected")
        } catch TVControlError.permissionDenied {}
        // Reconnecting by itself must not put a code on the TV.
        XCTAssertEqual(box.pairingsStarted, 0)

        let info = try await makeAdapter(id: id, expecting: id).connect()
        guard case .pin = info.pairingRequirement else { return XCTFail("Expected a code") }
    }

    func testSavedBoxThatHangsUpOnceStaysPaired() async throws {
        try await start { $0.isPaired = true; $0.hangsUpOnStrangers = true }
        let id = try await save()
        box.habits.isPaired = false
        let adapter = makeAdapter(id: id, expecting: id)
        async let connection = adapter.connect()
        try await eventually("Orbit never tried") { box.remoteConnections == 2 }
        box.habits.isPaired = true

        let info = try await connection
        XCTAssertEqual(info.state, .connected)
        XCTAssertTrue(isPaired(id))
        XCTAssertEqual(box.pairingsStarted, 0)
    }

    func testManyConnectionsSendEachPressOnceAndLeaveNothingBehind() async throws {
        try await start { $0.isPaired = true }
        let id = try await save()
        adapters = []
        var leftovers: [() -> AnyObject?] = []
        let before = box.keysPressed
        for round in 1...15 {
            let remote = makeAdapter(id: id, expecting: id)
            adapters = []
            let info = try await remote.connect()
            XCTAssertEqual(info.pairingRequirement, .none)
            try await remote.send(.up)
            try await eventually("The box never saw press \(round)") { box.keysPressed == before + round }
            await remote.disconnect()
            do { try await remote.send(.down); XCTFail("A press left after disconnecting") } catch {}
            leftovers.append { [weak remote] in remote }
        }
        try await eventually("Old connections stay in memory") { leftovers.allSatisfy { $0() == nil } }
        XCTAssertEqual(box.keysPressed, before + 15)
        XCTAssertEqual(box.pairingsStarted, 0)
        PairingCredentialStore.remove(platform: .androidTV, deviceID: id)
    }

    func testStoppedRemoteServiceIsExplained() async throws {
        try await start { $0.isPaired = true }
        let id = try await save()
        box.stop()
        try await Task.sleep(nanoseconds: 200_000_000)

        do {
            _ = try await makeAdapter(id: id, expecting: id).connect()
            XCTFail("Connected to a stopped service")
        } catch TVControlError.transport(let message) {
            XCTAssertEqual(ConnectionProblem(message: message).title, "No remote service")
        }
        XCTAssertTrue(isPaired(id), "A stopped service must not cost the pairing")
    }

    func testADifferentBoxAtASavedAddressIsNeverPaired() async throws {
        try await start()
        let other = "androidtv-" + String(repeating: "0", count: 32)
        do {
            _ = try await makeAdapter(id: other, expecting: other).connect()
            XCTFail("A different box was accepted")
        } catch TVControlError.otherDevice {}
        XCTAssertEqual(box.pairingsStarted, 0)
    }
}

final class AndroidTVWireTests: XCTestCase {
    private func message(_ bytes: [UInt8]) throws -> AndroidTVMessage {
        try XCTUnwrap(AndroidTVMessage(bytes))
    }

    func testAnEchoedEditNeverReplacesTheRealCounters() throws {
        let inject: [UInt8] = [0xa2, 0x01, 8, 0x0a, 2, 0x08, 7, 0x12, 2, 0x08, 9]
        let echo: [UInt8] = [0xaa, 0x01, 4, 0x08, 1, 0x10, 2]
        let show: [UInt8] = [0xb2, 0x01, 4, 0x12, 2, 0x08, 11]

        var field = AndroidTVTextField()
        field.read(try message(echo))
        XCTAssertEqual(Array(field.message(typing: "a")[3..<7]), [0x08, 1, 0x10, 2])
        field.read(try message(inject))
        field.read(try message(echo))
        XCTAssertEqual(Array(field.message(typing: "a")[3..<7]), [0x08, 7, 0x10, 9])
        field.read(try message(show))
        XCTAssertEqual(Array(field.message(typing: "a")[3..<7]), [0x08, 7, 0x10, 11])
    }

    func testMessagesSurviveAnySplitOrJoin() throws {
        let first = [UInt8](repeating: 1, count: 200)
        let second: [UInt8] = [8, 2]
        let stream = AndroidTVAppLinkCodec.frame(Data(first)) + AndroidTVAppLinkCodec.frame(Data(second))

        var joined = AndroidTVFrameReader()
        XCTAssertEqual(joined.append(stream), [first, second])

        var split = AndroidTVFrameReader()
        var messages: [[UInt8]] = []
        for byte in stream { messages += try XCTUnwrap(split.append(Data([byte]))) }
        XCTAssertEqual(messages, [first, second])
    }

    func testImpossibleLengthEndsTheStream() {
        var reader = AndroidTVFrameReader()
        XCTAssertNil(reader.append(Data([0xff, 0xff, 0xff, 0x7f])))
        var endless = AndroidTVFrameReader()
        XCTAssertNil(endless.append(Data([0xff, 0xff, 0xff, 0xff, 0xff])))
    }

    @MainActor
    func testIntroductionIsUnchanged() {
        // Exactly what earlier versions of Orbit sent, without the length.
        // Built in steps: Xcode 16 gives up on one long expression.
        var expected: [UInt8] = [0x0a, 35, 0x08, 0xee, 0x04, 0x12, 30]
        expected += [0x0a, 6]
        expected += Array("iPhone".utf8)
        expected += [0x12, 5]
        expected += Array("Orbit".utf8)
        expected += [0x18, 1, 0x22, 1]
        expected += Array("7".utf8)
        expected += [0x2a, 3]
        expected += Array("a.b".utf8)
        expected += [0x32, 3]
        expected += Array("1.0".utf8)

        XCTAssertEqual(
            AndroidTVRemoteSession.introduction(package: "a.b", build: "7"),
            expected
        )
    }

    func testPairingCodeUsesThePhoneThenTheTV() throws {
        func key() throws -> (SecKey, Data) {
            let secret = try XCTUnwrap(SecKeyCreateRandomKey([
                kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: 2048
            ] as CFDictionary, nil))
            let key = try XCTUnwrap(SecKeyCopyPublicKey(secret))
            let data = try XCTUnwrap(SecKeyCopyExternalRepresentation(key, nil) as Data?)
            return (key, data.subdata(in: 9..<265) + data.suffix(3))
        }
        let (phone, phoneNumbers) = try key()
        let (tv, tvNumbers) = try key()
        let expected = Array(SHA256.hash(data: phoneNumbers + tvNumbers + Data([0xab, 0xcd])))
        let code = String(format: "%02XABCD", expected[0])

        XCTAssertEqual(try AndroidTVPairingCode.secret(code: code, phone: phone, tv: tv), expected)
        for wrong in [String(format: "%02XABCD", expected[0] ^ 1), "12345", "ZZABCD", ""] {
            XCTAssertThrowsError(try AndroidTVPairingCode.secret(code: wrong, phone: phone, tv: tv))
        }
    }
}

import Network
import XCTest
@testable import Orbit

// What happens when something gets in the way: a subscription that ends, a
// call, another TV, a network that lies. TVs and purchases are pretend ones.

final class ProAccessTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_000)

    func testOnlyRunningOrbitPurchasesCount() {
        let later = now.addingTimeInterval(60)
        for ended in [
            OwnedPurchase(productID: "orbit.yearly", expires: now),
            OwnedPurchase(productID: "orbit.yearly", expires: later, isRevoked: true),
            OwnedPurchase(productID: "orbit.weekly", expires: later, isUpgraded: true),
            OwnedPurchase(productID: "orbit.lifetime", isRevoked: true),
            OwnedPurchase(productID: "somebody.else", expires: later)
        ] {
            XCTAssertFalse(ProAccess([ended], at: now).isPro, "\(ended)")
        }
        // Monthly isn't sold any more, but whoever has it keeps Pro.
        XCTAssertTrue(ProAccess([OwnedPurchase(productID: "orbit.monthly", expires: later)], at: now).isPro)
    }

    func testLifetimeNextToASubscription() {
        let soon = now.addingTimeInterval(60), later = now.addingTimeInterval(600)
        let lifetime = OwnedPurchase(productID: "orbit.lifetime")
        let weekly = OwnedPurchase(productID: "orbit.weekly", expires: soon, isTrial: true)
        let both = ProAccess([weekly, lifetime, OwnedPurchase(productID: "orbit.yearly", expires: later, renews: false)], at: now)
        XCTAssertEqual(both.activeProductID, "orbit.lifetime")
        XCTAssertTrue(both.paysBesidesLifetime)
        XCTAssertEqual(both.changes, soon)
        XCTAssertEqual(both.trialEnds, soon)
        var canceled = weekly
        canceled.renews = false
        XCTAssertFalse(ProAccess([canceled, lifetime], at: now).paysBesidesLifetime)
        XCTAssertNil(ProAccess([lifetime], at: now).changes)
    }
}

/// What the pretend App Store says is owned.
@MainActor
private final class PretendStore {
    var owned: [OwnedPurchase] = []
    var isSlow = false
    func answer() async -> [OwnedPurchase] {
        let answer = owned
        while isSlow { try? await Task.sleep(nanoseconds: 2_000_000) }
        return answer
    }
}

@MainActor
final class InterruptionTests: XCTestCase {
    private let keys = [
        AppSettings.Keys.savedDevices, AppSettings.Keys.selectedDeviceID, AppSettings.Keys.freeDeviceID,
        AppSettings.Keys.lastConnectedAt, AppSettings.Keys.lastReachedTV, AppSettings.Keys.pairedHistoryIDs
    ]
    private let first = TVDevice(id: "samsung-first", name: "First", platform: .samsung, host: "192.0.2.7")
    private let second = TVDevice(id: "samsung-second", name: "Second", platform: .samsung, host: "192.0.2.8")
    private let lifetime = OwnedPurchase(productID: "orbit.lifetime")
    private var store: PretendStore!
    private var model: AppModel!
    private var tvs: [PretendTV] = []

    override func setUp() async throws {
        clear()
        store = PretendStore()
    }
    override func tearDown() async throws {
        for device in model?.deviceStore.devices ?? [] { model.forget(device) }
        model = nil
        tvs = []
        clear()
    }
    private func clear() { keys.forEach(UserDefaults.standard.removeObject) }

    private func eventually(_ what: String, _ condition: () -> Bool) async {
        for _ in 0..<600 where !condition() { try? await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertTrue(condition(), what)
    }

    /// Two saved TVs, with the first as the Free one, and a connection.
    private func start(owning: [OwnedPurchase], on selected: TVDevice, prepare: @escaping (PretendTV) -> Void = { _ in }) async {
        store.owned = owning
        UserDefaults.standard.set(first.id, forKey: AppSettings.Keys.freeDeviceID)
        let store = store!
        model = AppModel.offline { await store.answer() }
        model.checkAddress = { _, _ in .silent }
        model.makeAdapter = { [unowned self] device, _ in
            let tv = PretendTV(device)
            prepare(tv)
            tvs.append(tv)
            return tv
        }
        model.deviceStore.addOrUpdate(first)
        if selected.id != first.id { model.deviceStore.addOrUpdate(second) }
        UserDefaults.standard.set(first.id, forKey: AppSettings.Keys.freeDeviceID)
        // The app asks at launch, too.
        if !store.isSlow { await model.purchases.refreshEntitlements() }
        model.connect()
        await eventually("Never tried to connect") { self.model.connectionState != .connecting }
    }

    private func presses(_ device: TVDevice) -> [String] {
        tvs.filter { $0.device.id == device.id }.flatMap(\.log).filter { $0 != "connect" && $0 != "disconnect" }
    }

    // MARK: Purchases

    func testAStoreThatNeverAnswersHoldsNobodyUp() async {
        let store = PretendStore()
        store.owned = [lifetime]
        let purchases = PurchaseManager(answerLimit: 0.05, owned: { await store.answer() })
        await purchases.refreshEntitlements()
        XCTAssertTrue(purchases.hasLifetime)

        store.isSlow = true
        store.owned = []
        await purchases.refreshEntitlements()
        XCTAssertTrue(purchases.hasLifetime, "Silence isn't a refund")
        store.isSlow = false
        await purchases.refreshEntitlements()
        XCTAssertFalse(purchases.isPremium, "The real answer counts")
    }

    func testAnOlderAnswerNeverReplacesANewerOne() async {
        var waiting: [CheckedContinuation<[OwnedPurchase], Never>] = []
        let purchases = PurchaseManager(owned: { await withCheckedContinuation { waiting.append($0) } })
        let before = Task { await purchases.refreshEntitlements() }
        await eventually("The first question") { waiting.count == 1 }
        let after = Task { await purchases.refreshEntitlements() }
        await eventually("The second question") { waiting.count == 2 }

        waiting[1].resume(returning: [lifetime])
        await after.value
        XCTAssertTrue(purchases.hasLifetime)
        waiting[0].resume(returning: [])
        await before.value
        XCTAssertTrue(purchases.hasLifetime)
    }

    func testAGapInTheListKeepsProButARefundEndsIt() async {
        var listed = [lifetime], byName: OwnedPurchase? = lifetime
        let purchases = PurchaseManager(latest: { _ in byName }, owned: { listed })
        await purchases.refreshEntitlements()
        listed = []
        await purchases.refreshEntitlements()
        XCTAssertTrue(purchases.hasLifetime)

        byName?.isRevoked = true
        await purchases.refreshEntitlements()
        XCTAssertFalse(purchases.isPremium)
    }

    /// Seen on a slow test machine: Apple's list took 20 seconds.
    func testAnAnswerThatComesAfterTheLimitStillCounts() async {
        var waiting: [CheckedContinuation<[OwnedPurchase], Never>] = []
        let purchases = PurchaseManager(answerLimit: 0.05, owned: {
            await withCheckedContinuation { waiting.append($0) }
        })
        await purchases.refreshEntitlements()
        await purchases.refreshEntitlements()
        XCTAssertFalse(purchases.entitlementsResolved)

        waiting[1].resume(returning: [lifetime])
        await eventually("The late answer was thrown away") { purchases.hasLifetime }
        // The older question's answer is even later, and out of date.
        waiting[0].resume(returning: [])
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(purchases.hasLifetime)
    }

    /// A clock that moves only when the test says so.
    @MainActor
    private final class TestClock {
        var now = Date(timeIntervalSince1970: 1_000_000)
        private var sleepers: [UUID: (until: Date, wake: CheckedContinuation<Void, Error>)] = [:]
        var waiting: Int { sleepers.count }

        func sleep(_ seconds: TimeInterval) async throws {
            let id = UUID(), until = now.addingTimeInterval(seconds)
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (wake: CheckedContinuation<Void, Error>) in
                    if Task.isCancelled { wake.resume(throwing: CancellationError()) } else { sleepers[id] = (until: until, wake: wake) }
                }
            } onCancel: {
                Task { @MainActor in self.end(id) }
            }
        }

        private func end(_ id: UUID) { sleepers.removeValue(forKey: id)?.wake.resume(throwing: CancellationError()) }

        func advance(by seconds: TimeInterval) {
            now.addTimeInterval(seconds)
            for (id, sleeper) in sleepers where sleeper.until <= now {
                sleepers[id] = nil
                sleeper.wake.resume()
            }
        }
    }

    /// An App Store that doesn't answer until told to, and stops when Orbit does.
    @MainActor
    private final class SilentStore {
        private(set) var open: [Int: CheckedContinuation<[OwnedPurchase], Never>] = [:]
        private(set) var asked = 0
        private(set) var mostOpen = 0

        func ask() async -> [OwnedPurchase] {
            asked += 1
            let number = asked
            return await withTaskCancellationHandler {
                await withCheckedContinuation { (wake: CheckedContinuation<[OwnedPurchase], Never>) in
                    if Task.isCancelled { wake.resume(returning: []) } else { open[number] = wake }
                    mostOpen = max(mostOpen, open.count)
                }
            } onCancel: {
                Task { @MainActor in self.answer(number, []) }
            }
        }
        func answer(_ number: Int, _ purchases: [OwnedPurchase]) { open.removeValue(forKey: number)?.resume(returning: purchases) }
    }

    func testQuestionsWithoutAnAnswerNeverPileUp() async {
        let clock = TestClock(), store = SilentStore()
        let purchases = PurchaseManager(now: { clock.now }, sleep: { try await clock.sleep($0) }, owned: { await store.ask() })
        var returned = 0
        for number in 1...20 {
            Task { await purchases.refreshEntitlements(); returned += 1 }
            await eventually("Question \(number)") { store.asked == number && store.open.count <= PurchaseManager.mostQuestions }
        }
        XCTAssertLessThanOrEqual(store.mostOpen, PurchaseManager.mostQuestions + 1)
        XCTAssertEqual(store.open.keys.sorted(), [1, 19, 20])
        await eventually("Everybody waits") { clock.waiting == 20 }
        XCTAssertEqual(returned, 0, "Nobody is told there is nothing before the time is up")

        clock.advance(by: 10)
        await eventually("Somebody is still held up") { returned == 20 && clock.waiting == 3 }
        // Silence unlocks nothing, and isn't taken for an answer.
        XCTAssertFalse(purchases.isPremium)
        XCTAssertFalse(purchases.entitlementsResolved)

        // The first question is answered at last, then a newer one, then nobody.
        store.answer(1, [])
        await eventually("The first answer") { purchases.entitlementsResolved }
        store.answer(20, [lifetime])
        await eventually("The newest answer") { purchases.hasLifetime }
        store.answer(19, [])
        await eventually("Something was left over") { store.open.isEmpty && clock.waiting == 0 }
        XCTAssertTrue(purchases.hasLifetime, "An older answer replaced a newer one")
    }

    func testSilenceNeitherGivesNorTakesButTimeRunsOut() async {
        let clock = TestClock(), store = SilentStore()
        let purchases = PurchaseManager(now: { clock.now }, sleep: { try await clock.sleep($0) }, owned: { await store.ask() })
        func ask(_ answer: [OwnedPurchase]?) async {
            let number = store.asked + 1
            let question = Task { await purchases.refreshEntitlements() }
            await eventually("Never asked") { store.open[number] != nil }
            if let answer { store.answer(number, answer) } else {
                let before = clock.waiting
                await eventually("No time limit") { clock.waiting >= max(1, before) }
                try? await Task.sleep(nanoseconds: 10_000_000)
                clock.advance(by: 10)
            }
            await question.value
        }
        // What Apple signed includes its grace period for a failed payment.
        let yearly = OwnedPurchase(productID: "orbit.yearly", expires: clock.now + 3600)
        await ask([yearly])
        XCTAssertTrue(purchases.isPremium)
        await ask(nil)
        XCTAssertTrue(purchases.isPremium, "Silence took Pro away")
        clock.now += 3590
        await ask(nil)
        XCTAssertFalse(purchases.isPremium, "Silence kept an ended subscription alive")

        // An ended or refunded purchase that Apple reports unlocks nothing.
        let report = Task { await purchases.heard(of: yearly) }
        await eventually("Never asked") { store.open[store.asked] != nil }
        try? await Task.sleep(nanoseconds: 10_000_000)
        clock.advance(by: 10)
        await report.value
        XCTAssertFalse(purchases.isPremium)

        await ask([lifetime])
        clock.now += 86_400 * 365
        await ask(nil)
        XCTAssertTrue(purchases.hasLifetime)
        var refunded = lifetime
        refunded.isRevoked = true
        await ask([refunded])
        XCTAssertFalse(purchases.isPremium)
    }

    func testAReportedPurchaseCountsWhileTheListIsSilentAndEndsWhenAppleSaysSo() async {
        var byName: OwnedPurchase? = lifetime, isSilent = true
        let purchases = PurchaseManager(answerLimit: 0.05, latest: { _ in byName }, owned: {
            if isSilent { try? await Task.sleep(for: .seconds(1)) }
            return []
        })
        await purchases.heard(of: lifetime)
        XCTAssertTrue(purchases.hasLifetime)
        // A report about another plan takes nothing away.
        await purchases.heard(of: OwnedPurchase(productID: "orbit.weekly", expires: .now + 3600))
        XCTAssertTrue(purchases.hasLifetime)
        XCTAssertTrue(purchases.hasActiveSubscription)

        // It was refunded before the list ever showed it.
        isSilent = false
        byName?.isRevoked = true
        await purchases.refreshEntitlements()
        XCTAssertFalse(purchases.hasLifetime)
    }

    func testABoughtPlanCountsAtOnceEvenWhenTheListIsOldAndSlow() async {
        let store = PretendStore()
        store.owned = [OwnedPurchase(productID: "orbit.weekly", expires: .now - 60)]
        let purchases = PurchaseManager(answerLimit: 0.05, owned: { await store.answer() })
        await purchases.refreshEntitlements()
        XCTAssertFalse(purchases.isPremium)
        store.isSlow = true
        await purchases.bought(OwnedPurchase(productID: "orbit.weekly", expires: .now + 3600))
        XCTAssertEqual(purchases.activeProductID, "orbit.weekly")
        store.isSlow = false
    }

    func testASubscriptionThatEndsWhileOrbitIsOpenEndsPro() async {
        await start(owning: [OwnedPurchase(productID: "orbit.weekly", expires: .now + 0.4)], on: second)
        XCTAssertTrue(model.purchases.isPremium)
        XCTAssertEqual(model.currentDevice?.id, second.id)

        await eventually("Pro never ended") { !self.model.purchases.isPremium }
        await eventually("Never went back to the Free TV") {
            self.model.currentDevice?.id == self.first.id && self.model.connectionState == .connected
        }
        // Nothing is lost: buying Pro again brings the second TV back.
        XCTAssertEqual(model.deviceStore.devices.map(\.id), [first.id, second.id])
        XCTAssertFalse(model.canUse(second))
        do {
            try await model.runShortcut(.press(.mute, times: 1), deviceID: second.id)
            XCTFail("A TV without Pro was controlled")
        } catch { XCTAssertEqual(error as? TVShortcutError, .otherTVNeedsPro) }
        XCTAssertFalse(presses(second).contains("mute"))

        store.owned = [lifetime]
        await model.purchases.refreshEntitlements()
        XCTAssertTrue(model.activate(second))
    }

    func testProThatArrivesWhileANewTVIsCheckedKeepsThatTV() async {
        var isStuck = true
        await start(owning: [], on: first) { [second] tv in tv.isStuck = tv.device.id == second.id && isStuck }
        model.select(second)
        await eventually("The second TV was never asked") { self.tvs.contains { $0.waiting == 1 } }
        store.owned = [lifetime]
        await model.purchases.refreshEntitlements()
        isStuck = false
        tvs.forEach { $0.isStuck = false }
        await eventually("Never connected") { self.model.connectionState == .connected }
        XCTAssertEqual(model.currentDevice?.id, second.id)
        XCTAssertFalse(model.proGateRequested)
        XCTAssertEqual(model.deviceStore.devices.count, 2)
    }

    func testAShortcutThatWaitedIsRefusedOnceProEnded() async {
        await start(owning: [lifetime], on: second)
        let tv = tvs.last!
        tv.isStuck = true
        let slow = Task { try await model.runShortcut(.press(.up, times: 1), deviceID: second.id) }
        await eventually("Never pressed") { tv.waiting == 1 }
        let waiting = Task { try await model.runShortcut(.press(.down, times: 1), deviceID: second.id) }
        try? await Task.sleep(nanoseconds: 30_000_000)
        store.owned = []
        await model.purchases.refreshEntitlements()
        tv.isStuck = false
        try? await slow.value
        do {
            try await waiting.value
            XCTFail("Pressed without Pro")
        } catch { XCTAssertEqual(error as? TVShortcutError, .otherTVNeedsPro) }
        XCTAssertFalse(presses(second).contains("down"))
    }

    func testAShortcutWaitingForTheRemoteIsRefusedOnceProEnded() async {
        var isStuck = false
        await start(owning: [lifetime], on: second) { [second] tv in tv.isStuck = isStuck && tv.device.id == second.id }
        // Would count as paired, so only Pro can stop the press.
        model.markConnected(second.id)
        isStuck = true
        model.refreshSelection()
        await eventually("Never connecting") { self.tvs.last?.waiting == 1 }
        let waiting = Task { try await model.runShortcut(.press(.down, times: 1), deviceID: second.id) }
        try? await Task.sleep(nanoseconds: 150_000_000)
        store.owned = []
        await model.purchases.refreshEntitlements()
        do {
            try await waiting.value
            XCTFail("Pressed without Pro")
        } catch { XCTAssertEqual(error as? TVShortcutError, .otherTVNeedsPro) }
        tvs.forEach { $0.isStuck = false }
        XCTAssertFalse(presses(second).contains("down"))
    }

    func testATVThatNeverWorkedDoesNotUseUpTheFreePlace() async {
        await start(owning: [], on: first) { [first] tv in
            if tv.device.id == first.id { tv.connectError = TVControlError.unsupported }
        }
        XCTAssertEqual(model.connectionState, .unavailable)
        let accepted = await model.prepareSelection(second)
        XCTAssertTrue(accepted)
        await eventually("The second TV never connected") {
            self.model.currentDevice?.id == self.second.id && self.model.connectionState == .connected
        }
        XCTAssertNil(model.pendingProCandidateName)
        XCTAssertFalse(model.proGateRequested)
        // Nothing saved is thrown away, and from here on the rule holds.
        XCTAssertEqual(Set(model.deviceStore.devices.map(\.id)), [first.id, second.id])
        XCTAssertFalse(model.activate(first))
        XCTAssertEqual(model.pendingProCandidateName, first.name)
    }

    func testProIsOfferedOnlyAfterTheRemoteWorked() async {
        let key = AppSettings.Keys.postPairingPaywallShown
        let shown = UserDefaults.standard.object(forKey: key)
        UserDefaults.standard.removeObject(forKey: key)
        defer { UserDefaults.standard.set(shown, forKey: key) }

        store.isSlow = true
        store.owned = [lifetime]
        await start(owning: [lifetime], on: first)
        XCTAssertFalse(model.mayOfferPro, "Nothing was pressed yet")
        model.send(.mute)
        await eventually("Never pressed") { self.model.deliveredPresses == 1 }
        XCTAssertFalse(model.mayOfferPro, "Apple hasn’t said yet whether this customer paid")
        store.isSlow = false
        await model.purchases.refreshEntitlements()
        XCTAssertFalse(model.mayOfferPro, "This customer paid")

        store.owned = []
        await model.purchases.refreshEntitlements()
        XCTAssertTrue(model.mayOfferPro)
        UserDefaults.standard.set(true, forKey: key)
        XCTAssertFalse(model.mayOfferPro, "Offered once")
    }

    func testWithoutAFreeTVOnRecordNotEveryTVIsFree() async {
        await start(owning: [lifetime], on: second)
        UserDefaults.standard.removeObject(forKey: AppSettings.Keys.freeDeviceID)
        store.owned = []
        await model.purchases.refreshEntitlements()
        XCTAssertTrue(model.canUse(second))
        XCTAssertFalse(model.canUse(first))
    }

    func testTheFreeTVWorksWhileTheAppStoreIsSilent() async throws {
        store.isSlow = true
        await start(owning: [], on: first)
        XCTAssertEqual(model.connectionState, .connected)
        XCTAssertFalse(model.purchases.entitlementsResolved)
        try await model.runShortcut(.press(.mute, times: 1), deviceID: first.id)
        XCTAssertEqual(presses(first), ["mute"])

        // Any other TV waits until Apple has answered.
        model.deviceStore.addOrUpdate(second)
        model.deviceStore.select(second)
        model.refreshSelection()
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertFalse(tvs.contains { $0.device.id == second.id && $0.log.contains("connect") })
        store.isSlow = false
        await eventually("Never went back to the Free TV") {
            self.model.currentDevice?.id == self.first.id && self.model.connectionState == .connected
        }
        XCTAssertFalse(tvs.contains { $0.device.id == second.id && $0.log.contains("connect") })
    }

    func testOldAnswersNeverReplaceNewerOnes() async {
        let store = store!
        let purchases = PurchaseManager(owned: { await store.answer() })
        store.isSlow = true
        let old = Task { await purchases.refreshEntitlements() }
        try? await Task.sleep(nanoseconds: 20_000_000)
        store.owned = [lifetime]
        let new = Task { await purchases.refreshEntitlements() }
        store.isSlow = false
        await old.value
        await new.value
        XCTAssertTrue(purchases.isPremium)
    }

    func testAPurchaseCountsBeforeAppleListsItButNotAfterItIsGone() async {
        let store = store!
        let purchases = PurchaseManager(owned: { await store.answer() })
        await purchases.bought(lifetime)
        XCTAssertTrue(purchases.isPremium)
        await purchases.refreshEntitlements()
        XCTAssertTrue(purchases.isPremium)
        store.owned = [lifetime]
        await purchases.refreshEntitlements()
        store.owned = []
        await purchases.refreshEntitlements()
        XCTAssertFalse(purchases.isPremium)
    }

    // MARK: Held buttons

    func testAForgottenHoldEndsByItself() async {
        await start(owning: [], on: first)
        model.holdLimit = 0.1
        model.nativeHold(.volumeUp, token: UUID(), pressed: true)
        await eventually("Never let go") { self.presses(self.first) == ["hold volumeUp", "release volumeUp"] }
    }

    func testAHeldButtonNeverReachesTheNextTV() async {
        await start(owning: [lifetime], on: first)
        model.deviceStore.addOrUpdate(second)
        model.deviceStore.select(first)
        let token = UUID()
        XCTAssertTrue(model.send(.up))
        XCTAssertTrue(model.send(.up, isRepeat: true))
        model.nativeHold(.down, token: token, pressed: true)
        await eventually("Never held") { self.presses(self.first).contains("hold down") }

        model.activate(second)
        await eventually("Never connected") {
            self.tvs.last?.device.id == self.second.id && self.model.connectionState == .connected
        }
        // The finger is still down on both.
        XCTAssertFalse(model.send(.up, isRepeat: true))
        model.nativeHold(.down, token: token, pressed: false)
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(presses(second), [])
        // A new touch works at once.
        XCTAssertTrue(model.send(.up))
        XCTAssertTrue(model.send(.up, isRepeat: true))
    }

    func testAHeldButtonDoesNotRestartAFailedConnection() async {
        await start(owning: [], on: first) { $0.connectError = TVControlError.unreachable }
        XCTAssertEqual(model.connectionState, .unavailable)
        let before = tvs.count + presses(first).count
        for _ in 0..<5 { XCTAssertFalse(model.send(.volumeUp, isRepeat: true)) }
        XCTAssertEqual(tvs.count + presses(first).count, before)
        XCTAssertEqual(model.connectionState, .unavailable)
    }

    func testLeavingOrbitWhileHoldingClosesThatTVsConnection() async {
        await start(owning: [], on: first)
        let tv = tvs.last!
        model.nativeHold(.up, token: UUID(), pressed: true)
        await eventually("Never held") { tv.log.contains("hold up") }
        model.releaseAllNativeHolds()
        model.appDidEnterBackground()
        await eventually("Never closed") { tv.log.last == "disconnect" }
        XCTAssertFalse(model.send(.up))
    }

    // MARK: Why there is no connection

    func testIOSSayingNoIsToldApartFromSilence() async {
        await start(owning: [], on: first) { $0.connectError = TVControlError.unreachable }
        XCTAssertEqual(model.connectionProblem, .unreachable)
        XCTAssertFalse(model.localNetworkAccessLikelyDenied)

        model.checkAddress = { _, _ in .denied }
        model.connectFromUserAction()
        await eventually("The reason was never found") { self.model.connectionProblem == .localNetworkOff }
        XCTAssertTrue(model.localNetworkAccessLikelyDenied)
        XCTAssertTrue(model.log.text(now: AppModel.uptime).contains("localNetworkOff"))
    }

    func testAnotherDeviceAtTheAddressIsNamed() async {
        await start(owning: [], on: first) { $0.connectError = TVControlError.otherDevice }
        XCTAssertEqual(model.connectionProblem, .otherDevice)
        XCTAssertEqual(ConnectionProblem(message: model.lastControlError).title, "Another device answered")
    }

    /// iOS ends a connection attempt by itself, for example when the phone
    /// moves to another Wi-Fi. Nobody asked for that, so Orbit tries again.
    func testAnAttemptThatIOSCancelledIsTriedAgain() async {
        await start(owning: [], on: first) { $0.connectError = CancellationError() }
        XCTAssertEqual(model.connectionState, .unavailable)
        XCTAssertEqual(model.connectionProblem, .unreachable)
        tvs.forEach { $0.connectError = nil }
        await eventually("Never tried again") { self.model.connectionState == .connected }
    }

    // MARK: Memory

    func testSwitchingTVsKeepsNoOldConnection() async {
        await start(owning: [lifetime], on: first)
        model.deviceStore.addOrUpdate(second)
        for index in 0..<10 {
            let next = index.isMultiple(of: 2) ? first : second
            model.activate(next)
            await eventually("Never connected") {
                self.tvs.last?.device.id == next.id && self.model.connectionState == .connected
            }
        }
        let old = tvs.dropLast().map { tv in { [weak tv] in tv != nil } }
        tvs = [tvs.last!]
        await eventually("Old connections stay in memory") { old.allSatisfy { !$0() } }
    }

    // MARK: Speed

    /// Looks all the time, so it measures finely. Gives up after 5 seconds.
    private func soon(_ condition: () -> Bool) async {
        let end = ContinuousClock.now + .seconds(5)
        while !condition() {
            guard ContinuousClock.now < end else { return XCTFail("Took far too long") }
            await Task.yield()
        }
    }

    /// Orbit's own part of the wait, against a TV that answers at once.
    /// Limits are about a hundred times what a MacBook Air M4 measured (0.06 and 1 ms),
    /// so a busy test machine passes and a real slowdown doesn't.
    func testOrbitItselfAddsNoNoticeableDelay() async {
        await start(owning: [lifetime], on: first)
        model.deviceStore.addOrUpdate(second)
        model.deviceStore.select(first)
        let clock = ContinuousClock()

        let tv = tvs.last!
        let press = await clock.measure {
            for count in 1...200 {
                model.send(count.isMultiple(of: 2) ? .up : .down)
                await soon { tv.log.count > count }
            }
        } / 200
        let change = await clock.measure {
            model.activate(second)
            await soon { tvs.last?.device.id == second.id && model.connectionState == .connected }
        }
        print("BASELINE press \(press), change of TV \(change)")
        XCTAssertLessThan(press, .milliseconds(5))
        XCTAssertLessThan(change, .milliseconds(100))
    }

    func testASamsungConnectionLeavesNoSessionBehind() async {
        weak var session: URLSession?
        autoreleasepool {
            let adapter = SamsungTizenAdapter(device: first)
            session = adapter.restSession
        }
        await eventually("The session stays in memory") { session == nil }
    }
}

final class ConnectionEvidenceTests: XCTestCase {
    func testEvidenceNeverOverrulesWhatIsKnown() {
        for known in [TVConnectionProblem.notAllowed, .incompatible, .otherDevice] {
            XCTAssertEqual(known.refined(by: .denied), known)
        }
        XCTAssertEqual(TVConnectionProblem.unreachable.refined(by: .silent), .unreachable)
        XCTAssertEqual(TVConnectionProblem.unreachable.refined(by: .refused), .notReady)
        XCTAssertEqual(TVConnectionProblem.asleep.refined(by: .refused), .asleep)
        XCTAssertEqual(TVConnectionProblem.asleep.refined(by: .noNetwork), .noNetwork)
    }

    func testTheLogStaysShortAndSaysTheSameThingOnce() {
        var log = TVEventLog()
        for time in 0..<50 {
            log.add(.connecting, at: Double(time))
            log.add(.problem(.unreachable), at: Double(time))
        }
        XCTAssertEqual(log.events.map(\.event), [.connecting, .problem(.unreachable)])
        for time in 0..<100 { log.add(time.isMultiple(of: 2) ? .leftOrbit : .backInOrbit, at: Double(time)) }
        XCTAssertEqual(log.events.count, 40)
        for took in [0.01, 0.02, 0.5] { log.sent(took: took) }
        XCTAssertEqual(log.pressTimes, "3 sent, usually 20 ms, slowest 500 ms")
    }
}

final class UntrustedNetworkTests: XCTestCase {
    private func reply(_ location: String, from sender: String = "192.168.1.5", padding: Int = 0) -> SSDPResponse? {
        SSDPResponse.reply(
            Data(("HTTP/1.1 200 OK\r\nLOCATION: \(location)\r\nST: ssdp:all\r\n" +
                "X: \(String(repeating: "x", count: padding))\r\n\r\n").utf8),
            from: sender
        )
    }

    func testADeviceCanOnlyPointAtItself() {
        XCTAssertNotNil(reply("http://192.168.1.5:8001/dmr"))
        for location in [
            "http://192.168.1.6:8001/dmr", "http://example.com/dd.xml", "https://192.168.1.5/",
            "file:///etc/hosts", "http://192.168.1.5@192.168.1.6/", "http://a:b@192.168.1.5/"
        ] {
            XCTAssertNil(reply(location), location)
        }
        XCTAssertNil(reply("http://8.8.8.8/", from: "8.8.8.8"))
        XCTAssertNil(reply("http://192.168.1.5/", padding: SSDPResponse.largestReply))
        let twice = "HTTP/1.1 200 OK\r\nLOCATION: http://192.168.1.6/\r\nLOCATION: http://192.168.1.5/\r\n\r\n"
        XCTAssertNil(SSDPResponse.reply(Data(twice.utf8), from: "192.168.1.5"))
    }

    func testAnnouncedAddressesMustBeInsideTheHome() {
        func text(_ host: String) -> String? { LocalHost.text(NWEndpoint.Host(host)) }
        XCTAssertEqual(text("192.168.1.5"), "192.168.1.5")
        XCTAssertEqual(text("192.168.1.5%lo0"), "192.168.1.5")
        XCTAssertEqual(text("::ffff:10.0.0.4"), "10.0.0.4")
        XCTAssertNotNil(text("fd00::1"))
        XCTAssertNotNil(text("fe80::1%lo0"))
        for host in ["8.8.8.8", "172.32.0.1", "2001:4860:4860::8888", "::ffff:8.8.8.8", "example.com"] {
            XCTAssertNil(text(host), host)
        }
    }

    /// Cut, flipped and random bytes: whatever arrives, reading it must end.
    func testDamagedMessagesAreRefusedNotFollowed() {
        var state: UInt64 = 42
        func next(_ limit: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state >> 33) % UInt64(limit))
        }
        let ssdp = Array("HTTP/1.1 200 OK\r\nLOCATION: http://192.168.1.5:80/\r\nST: a\r\n\r\n".utf8)
        let xml = Array("<root><device><manufacturer>Vestel</manufacturer><mac>00</mac></device></root>".utf8)
        let proto = AndroidTVWire.bytes(1, AndroidTVWire.number(2, 300) + AndroidTVWire.text(3, "tv"))
        for _ in 0..<2_000 {
            for original in [ssdp, xml, proto] {
                var bytes = original
                for _ in 0...next(4) { bytes[next(bytes.count)] = UInt8(next(256)) }
                bytes = Array(bytes.prefix(1 + next(bytes.count)))
                let data = Data(bytes)
                if let reply = SSDPResponse.reply(data, from: "192.168.1.5") {
                    XCTAssertEqual(reply.location.host, "192.168.1.5")
                }
                _ = TVDescriptionParser.fields(in: data)
                _ = AndroidTVMessage(bytes)
                var reader = AndroidTVFrameReader()
                _ = reader.append(data)
            }
        }
    }
}

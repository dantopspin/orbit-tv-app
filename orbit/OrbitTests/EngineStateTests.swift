import AVFAudio
import XCTest
@testable import Orbit

// What Orbit knows about a TV, what each kind of press may do, and the whole
// app model against pretend TVs that misbehave. No real TV is involved.

/// Gives the same "random" numbers every time, so a failure can be repeated.
private struct SteadyRandom: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state ^ (state >> 29)
    }
}

final class KnownStateTests: XCTestCase {
    private func state(_ change: (inout TVLiveState) -> Void) -> TVLiveState {
        var state = TVLiveState()
        change(&state)
        return state
    }

    func testAReportIsConfirmedAndGoesStaleWithTheConnection() {
        var known = TVKnownState(deviceID: "tv")
        XCTAssertEqual(known.knowledge(of: .volume), .unknown)
        known.connected(with: state { $0.volume = 12; $0.powerState = .connected }, at: 1)
        XCTAssertEqual(known.knowledge(of: .volume), .confirmed)
        XCTAssertEqual(known.confirmed.volume, 12)

        known.lostContact()
        XCTAssertEqual(known.knowledge(of: .volume), .stale)
        // A lost connection isn't "off".
        XCTAssertEqual(known.values.powerState, .connected)
        XCTAssertEqual(known.confirmed, TVLiveState())
        XCTAssertEqual(known.lastHeard, 1)
    }

    func testAGuessIsNeverShownAsFactAndOldNewsDoesNotReplaceIt() {
        var known = TVKnownState(deviceID: "tv")
        let first = state { $0.foregroundAppID = "home"; $0.volume = 5 }
        known.connected(with: first, at: 0)
        known.estimate(.foregroundApp, at: 0.5) { $0.foregroundAppID = "netflix" }
        XCTAssertEqual(known.knowledge(of: .foregroundApp), .estimated)
        XCTAssertNil(known.confirmed.foregroundAppID)

        // Only the volume is news here.
        known.report(state { $0.foregroundAppID = "home"; $0.volume = 6 }, at: 1)
        XCTAssertEqual(known.values.foregroundAppID, "netflix")
        known.report(state { $0.foregroundAppID = "netflix"; $0.volume = 6 }, at: 2)
        XCTAssertEqual(known.knowledge(of: .foregroundApp), .confirmed)
        known.estimate(.foregroundApp, at: 0.5) { $0.foregroundAppID = "netflix" }
        XCTAssertEqual(known.knowledge(of: .foregroundApp), .confirmed)
    }

    func testAPressIsVerifiedOnlyByAChangeInItsOwnDirectionAndInTime() {
        var known = TVKnownState(deviceID: "tv")
        known.connected(with: state { $0.volume = 10 }, at: 0)
        known.sent(.volumeUp, delivery: .acknowledged, took: 0.1, at: 1)
        XCTAssertEqual(known.lastCommand?.delivery, .acknowledged)
        known.answered(state { $0.volume = 9 }, at: 1.5)
        XCTAssertEqual(known.lastCommand?.delivery, .acknowledged)
        known.answered(state { $0.volume = 10 }, at: 2)
        XCTAssertEqual(known.lastCommand?.delivery, .verified)

        known.sent(.volumeUp, delivery: .transmitted, took: 0.1, at: 10)
        known.answered(state { $0.volume = 20 }, at: 14)
        XCTAssertEqual(known.lastCommand?.delivery, .transmitted)
    }

    func testPlaybackIsAGuessUnlessTheTVReportsIt() {
        var silent = TVKnownState(deviceID: "a")
        silent.connected(with: TVLiveState(), at: 0)
        silent.sent(.pause, delivery: .transmitted, took: 0, at: 1)
        XCTAssertEqual(silent.knowledge(of: .playback), .estimated)

        var talking = TVKnownState(deviceID: "b")
        talking.connected(with: state { $0.playback = .playing }, at: 0)
        talking.sent(.pause, delivery: .transmitted, took: 0, at: 1)
        XCTAssertEqual(talking.confirmed.playback, .playing)
    }

    func testQualityNeedsAFewAnswers() {
        var known = TVKnownState(deviceID: "tv")
        known.connected(with: TVLiveState(), at: 0)
        known.sent(.up, delivery: .transmitted, took: 9, at: 1)
        for _ in 0..<2 { known.sent(.up, delivery: .acknowledged, took: 0.1, at: 1) }
        XCTAssertEqual(known.linkQuality, .unknown)
        known.sent(.up, delivery: .acknowledged, took: 0.1, at: 1)
        XCTAssertEqual(known.linkQuality, .good)
        for _ in 0..<3 { known.sent(.up, delivery: .acknowledged, took: 2, at: 1) }
        XCTAssertEqual(known.linkQuality, .slow)
    }

    func testAnAnswerNeverReplacesNewsThatCameAfterTheQuestion() {
        var known = TVKnownState(deviceID: "tv")
        known.connected(with: TVLiveState(), at: 0)
        known.answered(state { $0.foregroundAppID = "home"; $0.volume = 5 }, askedAt: 0, at: 1)
        // Orbit opens an app while the next question is on its way.
        known.estimate(.foregroundApp, at: 3) { $0.foregroundAppID = "netflix" }
        known.answered(state { $0.foregroundAppID = "home"; $0.volume = 8 }, askedAt: 2, at: 4)
        XCTAssertEqual(known.values.foregroundAppID, "netflix")
        XCTAssertEqual(known.confirmed.volume, 8)
        known.answered(state { $0.foregroundAppID = "netflix"; $0.volume = 8 }, askedAt: 5, at: 6)
        XCTAssertEqual(known.confirmed.foregroundAppID, "netflix")
    }

    func testAnOldAnswerIsForgottenButAReportIsNot() {
        var asked = TVKnownState(deviceID: "a")
        asked.connected(with: TVLiveState(), at: 0)
        asked.answered(state { $0.volume = 5; $0.powerState = .connected }, askedAt: 0, at: 10)
        asked.forgetOldAnswers(at: 10 + TVKnownState.answerLifetime)
        XCTAssertEqual(asked.confirmed.volume, 5)
        asked.forgetOldAnswers(at: 11 + TVKnownState.answerLifetime)
        XCTAssertEqual(asked.knowledge(of: .volume), .unknown)
        // No answer isn't "off".
        XCTAssertNil(asked.confirmed.powerState)
        XCTAssertTrue(asked.isInContact)

        // A TV that reports changes by itself would have said so.
        var reports = TVKnownState(deviceID: "b")
        reports.connected(with: state { $0.volume = 5 }, at: 0)
        reports.forgetOldAnswers(at: 9_999)
        XCTAssertEqual(reports.confirmed.volume, 5)
    }

    /// Whatever happens in whatever order: nothing is confirmed without
    /// contact, and a confirmed volume is always the last one the TV gave.
    func testAnyOrderOfEventsKeepsTheRules() {
        for seed in 0..<300 {
            var random = SteadyRandom(state: UInt64(seed))
            var known = TVKnownState(deviceID: "tv")
            var last: Int?
            // A TV either reports by itself or answers questions, never both.
            let reports = seed.isMultiple(of: 2)
            for step in 0..<60 {
                let time = Double(step)
                let volume = Int.random(in: 0...100, using: &random)
                switch Int.random(in: 0..<6, using: &random) {
                case 0: known.connected(with: state { $0.volume = volume }, at: time); last = volume
                case 1: known.lostContact()
                case 2 where known.isInContact && reports: known.report(state { $0.volume = volume }, at: time); last = volume
                case 3 where known.isInContact && !reports: known.answered(state { $0.volume = volume }, at: time); last = volume
                case 4: known.sent(.volumeUp, delivery: .transmitted, took: 0, at: time)
                default: known.estimate(.input, at: time) { $0.inputID = "hdmi1" }
                }
                if known.isInContact {
                    XCTAssertEqual(known.confirmed.volume, last, "seed \(seed), step \(step)")
                } else {
                    XCTAssertEqual(known.confirmed, TVLiveState(), "seed \(seed), step \(step)")
                    for field in TVKnownState.Field.allCases {
                        XCTAssertTrue([.stale, .unknown].contains(known.knowledge(of: field)), "seed \(seed)")
                    }
                }
            }
        }
    }
}

@MainActor
final class CommandPolicyTests: XCTestCase {
    private final class Clock { var time: TimeInterval = 0 }

    private func blocked(_ queue: RemoteCommandQueue) async -> () -> Void {
        let gate = AsyncStream<Void>.makeStream()
        queue.enqueue(command: .info, coalescing: false) { for await _ in gate.stream {} }
        await Task.yield()
        return { gate.continuation.finish() }
    }

    func testOnlyOnePowerPressWaitsAndArrowsAreBounded() async {
        let queue = RemoteCommandQueue()
        let open = await blocked(queue)
        var sent: [RemoteCommand] = []
        XCTAssertTrue(queue.enqueue(command: .power, coalescing: false) { sent.append(.power) })
        XCTAssertFalse(queue.enqueue(command: .power, coalescing: false) { sent.append(.power) })
        for _ in 0..<30 { queue.enqueue(command: .up, coalescing: false) { sent.append(.up) } }
        open()
        await queue.waitUntilIdle()
        XCTAssertEqual(sent, [.power] + Array(repeating: .up, count: 8))
        // The way is free again afterwards.
        XCTAssertTrue(queue.enqueue(command: .power, coalescing: false) {})
    }

    func testArrowsExpireBeforeVolume() async {
        let clock = Clock()
        let queue = RemoteCommandQueue { clock.time }
        let open = await blocked(queue)
        var sent: [RemoteCommand] = []
        for command in [RemoteCommand.up, .volumeUp] {
            queue.enqueue(command: command, coalescing: false) { sent.append(command) }
        }
        clock.time = 3
        open()
        await queue.waitUntilIdle()
        XCTAssertEqual(sent, [.volumeUp])
    }

    /// 23 is another channel than 123.
    func testAChannelNumberArrivesWholeOrNotAtAll() async {
        let clock = Clock()
        let queue = RemoteCommandQueue { clock.time }
        let open = await blocked(queue)
        var sent: [RemoteCommand] = []
        queue.enqueue(command: .digit1, coalescing: false) { sent.append(.digit1) }
        clock.time = 3
        queue.enqueue(command: .digit2, coalescing: false) { sent.append(.digit2) }
        queue.enqueue(command: .select, coalescing: false) { sent.append(.select) }
        queue.enqueue(command: .digit5, coalescing: false) { sent.append(.digit5) }
        clock.time = 5
        open()
        await queue.waitUntilIdle()
        XCTAssertEqual(sent, [.select, .digit5])
    }

    func testCancellingFreesTheWaitingRoom() async {
        let queue = RemoteCommandQueue()
        let open = await blocked(queue)
        for _ in 0..<8 { queue.enqueue(command: .up, coalescing: false) { XCTFail("Cancelled") } }
        queue.cancel()
        open()
        var sent = 0
        for _ in 0..<8 { XCTAssertTrue(queue.enqueue(command: .up, coalescing: false) { sent += 1 }) }
        await queue.waitUntilIdle()
        XCTAssertEqual(sent, 8)
    }

    /// Random presses, waits and releases: order is kept, nothing expired is
    /// sent, and every release goes out.
    func testRandomPressesKeepTheirRules() async {
        for seed in 0..<60 {
            var random = SteadyRandom(state: UInt64(seed))
            let clock = Clock()
            let queue = RemoteCommandQueue { clock.time }
            let open = await blocked(queue)
            var sent: [Int] = []
            var releases: Set<Int> = []
            var pressedAt: [Int: (time: TimeInterval, command: RemoteCommand)] = [:]
            for number in 0..<40 {
                let command = [RemoteCommand.up, .down, .volumeUp, .power, .home].randomElement(using: &random)!
                let isRelease = Int.random(in: 0..<5, using: &random) == 0
                clock.time += Double.random(in: 0...0.3, using: &random)
                pressedAt[number] = (clock.time, command)
                if queue.enqueue(command: command, coalescing: false, isRelease: isRelease, { sent.append(number) }), isRelease {
                    releases.insert(number)
                }
            }
            open()
            await queue.waitUntilIdle()
            XCTAssertEqual(sent, sent.sorted(), "seed \(seed)")
            XCTAssertTrue(releases.isSubset(of: sent), "seed \(seed)")
            for number in sent where !releases.contains(number) {
                let press = pressedAt[number]!
                XCTAssertLessThanOrEqual(clock.time - press.time, RemoteCommandPolicy.of(press.command).lifetime, "seed \(seed)")
            }
        }
    }

    func testASleepingTVIsTriedLessOften() {
        XCTAssertEqual((0..<6).map { TVReconnectPolicy.delay(attempt: $0, isAsleep: false) }, [1, 2, 5, 10, 30, 30])
        XCTAssertEqual((0..<5).map { TVReconnectPolicy.delay(attempt: $0, isAsleep: true) }, [3, 8, 15, 30, 30])
        XCTAssertEqual((1..<7).map { TVReconnectPolicy.searchPause(searches: $0) }, [30, 60, 120, 240, 300, 300])
        XCTAssertEqual(TVReconnectPolicy.searchPause(searches: .max), 300)
    }
}

// MARK: The app model against pretend TVs

@MainActor
final class PretendTV: TVControlling {
    let device: TVDevice
    var info = TVConnectionInfo(
        state: .connected, capabilities: [.appLaunching, .inputSelection, .volume, .power, .nativePressRelease],
        pairingRequirement: .none
    )
    var liveState = TVLiveState()
    var answer: TVLiveState?
    var delivery = TVDelivery.acknowledged
    var sendError: Error?
    var connectError: Error?
    /// The TV answers nothing until this is false again.
    var isStuck = false
    private(set) var waiting = 0
    private(set) var log: [String] = []
    let events: AsyncStream<TVAdapterEvent>
    let say: AsyncStream<TVAdapterEvent>.Continuation

    init(_ device: TVDevice) {
        self.device = device
        (events, say) = AsyncStream<TVAdapterEvent>.makeStream()
    }

    private func wait() async throws {
        waiting += 1
        defer { waiting -= 1 }
        while isStuck { try await Task.sleep(nanoseconds: 2_000_000) }
    }

    func connect() async throws -> TVConnectionInfo {
        log.append("connect")
        try await wait()
        stages.forEach { onStage?($0) }
        if let connectError { throw connectError }
        return info
    }
    func disconnect() async { log.append("disconnect") }
    private(set) var questions = 0
    func readState() async -> TVLiveState? { questions += 1; return answer }
    var onStage: ((TVConnectionStage) -> Void)?
    /// What it proves before it answers.
    var stages: [TVConnectionStage] = []
    func send(_ command: RemoteCommand) async throws {
        try await wait()
        log.append(command.rawValue)
        if let sendError { throw sendError }
    }
    func beginPress(_ command: RemoteCommand) async throws { log.append("hold \(command.rawValue)") }
    func endPress(_ command: RemoteCommand) async throws { log.append("release \(command.rawValue)") }
    func send(text: String) async throws { log.append(text) }
    func apps() async throws -> [TVApp] { [] }
    func inputs() async throws -> [TVInput] { [] }
    func launch(app: TVApp) async throws { try await wait(); log.append("open \(app.id)") }
    func confirmLaunch() async throws {}
    func select(input: TVInput) async throws { log.append("input \(input.id)") }
}

@MainActor
final class EngineModelTests: XCTestCase {
    private let keys = [
        AppSettings.Keys.savedDevices, AppSettings.Keys.selectedDeviceID, AppSettings.Keys.freeDeviceID,
        AppSettings.Keys.lastConnectedAt, AppSettings.Keys.lastReachedTV, AppSettings.Keys.pairedHistoryIDs
    ]
    private var model: AppModel!
    private var tvs: [PretendTV] = []

    override func setUp() async throws { clear() }
    override func tearDown() async throws {
        if let device = model?.currentDevice { model.forget(device) }
        model = nil
        tvs = []
        clear()
    }
    private func clear() { keys.forEach(UserDefaults.standard.removeObject) }

    private func eventually(_ what: String, _ condition: () -> Bool) async {
        for _ in 0..<600 where !condition() { try? await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertTrue(condition(), what)
    }

    /// A model that is connected to the returned TV.
    private func connected(_ prepare: @escaping (PretendTV) -> Void = { _ in }) async -> PretendTV {
        model = AppModel.offline()
        model.makeAdapter = { [unowned self] device, _ in
            let tv = PretendTV(device)
            prepare(tv)
            tvs.append(tv)
            return tv
        }
        let device = TVDevice(id: "samsung-test-1", name: "Test TV", platform: .samsung, host: "192.0.2.7")
        model.deviceStore.addOrUpdate(device)
        model.connect()
        await eventually("Never connected") { self.model.connectionState != .connecting && !self.tvs.isEmpty }
        // A crash here would restart the whole app for the next test.
        return tvs.last ?? PretendTV(device)
    }

    func testASentPressDoesNotTurnAStandbyTVOn() async {
        let tv = await connected { $0.info.state = .off; $0.liveState.powerState = .off }
        XCTAssertEqual(model.connectionState, .off)
        model.send(.power)
        await eventually("Power wasn't sent") { tv.log.contains("power") }
        XCTAssertEqual(model.connectionState, .off)
        tv.say.yield(.liveStateChanged({ var state = TVLiveState(); state.powerState = .connected; return state }()))
        await eventually("The TV's own word was ignored") { self.model.connectionState == .connected }
        XCTAssertEqual(model.knownState.lastCommand?.delivery, .verified)
    }

    func testTheTVIsAskedOnceAfterQuickPresses() async {
        let tv = await connected()
        tv.answer = { var state = TVLiveState(); state.volume = 31; return state }()
        for _ in 0..<3 { model.send(.volumeUp) }
        await eventually("The volume was never read") { self.model.liveTVState.volume == 31 }
        XCTAssertEqual(tv.log.filter { $0 == "volumeUp" }.count, 3)
        XCTAssertEqual(model.knownState.knowledge(of: .volume), .confirmed)
    }

    func testTheVolumeIsReadAgainAfterAHeldButton() async {
        let tv = await connected()
        tv.answer = { var state = TVLiveState(); state.volume = 44; return state }()
        let token = UUID()
        model.nativeHold(.volumeUp, token: token, pressed: true)
        await eventually("Never held") { tv.log.contains("hold volumeUp") }
        model.nativeHold(.volumeUp, token: token, pressed: false)
        await eventually("The new volume was never read") { self.model.liveTVState.volume == 44 }
    }

    /// Somebody uses the TV's own remote.
    func testAChangeMadeWithoutOrbitIsNoticed() async {
        let tv = await connected()
        model.stateInterval = 0.02
        tv.answer = { var state = TVLiveState(); state.volume = 12; return state }()
        await eventually("Never read") { self.model.liveTVState.volume == 12 }
        tv.answer = { var state = TVLiveState(); state.volume = 20; state.powerState = .off; return state }()
        await eventually("The change was missed") { self.model.liveTVState.volume == 20 }
        XCTAssertEqual(model.connectionState, .off)
        // Silence says nothing about power.
        tv.answer = nil
        try? await Task.sleep(nanoseconds: 60_000_000)
        XCTAssertEqual(model.connectionState, .off)
        XCTAssertEqual(tv.log, ["connect"])
    }

    func testATVThatCannotBeAskedIsLeftAlone() async {
        let tv = await connected()
        model.stateInterval = 0.01
        try? await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(tv.questions, 1)
    }

    func testTheReportSaysWhereTheConnectionStopped() async {
        _ = await connected { $0.stages = [.network]; $0.connectError = TVControlError.otherDevice }
        await eventually("Never failed") { self.model.connectionReport?.failure != nil }
        XCTAssertEqual(model.connectionReport?.reached, .network)
        XCTAssertEqual(model.connectionReport?.failure, .init(stage: .identity, isConfirmed: true))
        XCTAssertFalse(model.connectionReport!.text.contains("192.0.2.7"))
        XCTAssertFalse(model.connectionReport!.text.contains("Test TV"))
    }

    func testAnAttemptThatWasGivenUpReportsNothing() async {
        let old = await connected()
        let tell = old.onStage
        XCTAssertEqual(model.connectionReport?.reached, .connected)
        model.networkAvailabilityChanged(false)
        model.networkAvailabilityChanged(true)
        await eventually("Never came back") { self.model.connectionState == .connected && self.tvs.count > 1 }
        let report = model.connectionReport
        tell?(.connected)
        XCTAssertEqual(model.connectionReport, report)
    }

    func testALostConnectionIsNotOffAndItsLateNewsIsIgnored() async {
        let tv = await connected { $0.liveState.volume = 9 }
        XCTAssertEqual(model.liveTVState.volume, 9)
        tv.say.yield(.disconnected(message: nil))
        await eventually("The loss wasn't noticed") { self.model.connectionState != .connected }
        XCTAssertNotEqual(model.connectionState, .off)
        XCTAssertEqual(model.connectionProblem, .unreachable)
        XCTAssertNil(model.liveTVState.volume)
        tv.say.yield(.liveStateChanged({ var state = TVLiveState(); state.volume = 50; return state }()))
        try? await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertNil(model.liveTVState.volume)
    }

    func testATVThatSaidItWasTurningOffCountsAsAsleep() async {
        let tv = await connected()
        tv.say.yield(.liveStateChanged({ var state = TVLiveState(); state.powerState = .off; return state }()))
        await eventually("Off was ignored") { self.model.connectionState == .off }
        tv.say.yield(.disconnected(message: nil))
        await eventually("The loss wasn't noticed") { self.model.connectionProblem == .asleep }
    }

    func testARefusedTVIsNotCalledUnreachable() async {
        _ = await connected { $0.connectError = TVControlError.permissionDenied("No") }
        XCTAssertEqual(model.connectionProblem, .notAllowed)
    }

    func testAnUncertainPowerPressIsNotOfferedAgain() async {
        let tv = await connected()
        tv.sendError = TVControlError.unreachable
        model.send(.power)
        await eventually("Power wasn't sent") { tv.log.contains("power") && self.model.lastControlError != nil }
        XCTAssertNil(model.lastFailedCommand)
    }

    func testTwoTapsOpenAnAppOnce() async {
        let tv = await connected { $0.info.capabilities.insert(.appLaunching) }
        tv.isStuck = true
        let app = TVApp(id: "netflix", name: "Netflix")
        let first = Task { await model.launch(app) }
        await eventually("The first tap never reached the TV") { tv.waiting == 1 }
        let second = await model.launch(app)
        tv.isStuck = false
        let opened = await first.value
        XCTAssertTrue(opened)
        XCTAssertFalse(second)
        XCTAssertEqual(tv.log.filter { $0 == "open netflix" }.count, 1)
        XCTAssertEqual(model.knownState.knowledge(of: .foregroundApp), .estimated)
    }

    func testAShortcutPressIsDoneOnlyOnceTheTVHasIt() async throws {
        let tv = await connected()
        try await model.runShortcut(.press(.mute, times: 1), deviceID: tv.device.id)
        XCTAssertTrue(tv.log.contains("mute"))
        XCTAssertEqual(tvs.count, 1)

        tv.sendError = TVControlError.unreachable
        do {
            try await model.runShortcut(.press(.mute, times: 1), deviceID: tv.device.id)
            XCTFail("A press that failed was reported as done")
        } catch let error as TVShortcutError {
            XCTAssertEqual(error, .unreachable("Test TV"))
        }
    }

    func testAWidgetForAForgottenTVPressesNothing() async {
        let tv = await connected()
        do {
            try await model.runShortcut(.press(.mute, times: 1), deviceID: "samsung-gone")
            XCTFail("Another TV was pressed instead")
        } catch {}
        XCTAssertFalse(tv.log.contains("mute"))
    }

    func testALateWatchPressBehindASlowTVIsDropped() async {
        let tv = await connected()
        tv.isStuck = true
        let slow = Task { try await model.runShortcut(.press(.up, times: 1), deviceID: tv.device.id) }
        await eventually("The first press never reached the TV") { tv.waiting == 1 }
        let late = Task { try await model.runShortcut(.press(.down, times: 1), deviceID: tv.device.id, lifetime: 0.05) }
        try? await Task.sleep(nanoseconds: 120_000_000)
        tv.isStuck = false
        try? await slow.value
        do { try await late.value; XCTFail("A late press was sent") } catch {}
        XCTAssertFalse(tv.log.contains("down"))
    }

    func testWaitingPressesNeverReachTheNextTV() async {
        let first = await connected()
        first.isStuck = true
        for _ in 0..<4 { model.send(.up) }
        model.forget(first.device)
        let second = TVDevice(id: "samsung-test-2", name: "Second", platform: .samsung, host: "192.0.2.8")
        model.deviceStore.addOrUpdate(second)
        model.connect()
        first.isStuck = false
        await eventually("The second TV never connected") {
            self.tvs.last?.device.id == second.id && self.model.connectionState == .connected
        }
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertFalse(tvs.last!.log.contains("up"))
        XCTAssertEqual(model.knownState.deviceID, second.id)
    }

    func testAHeldButtonIsReleasedOnce() async {
        let tv = await connected()
        let token = UUID()
        model.nativeHold(.up, token: token, pressed: true)
        await eventually("Never held") { tv.log.contains("hold up") }
        model.nativeHold(.up, token: token, pressed: false)
        model.nativeHold(.up, token: token, pressed: false)
        await eventually("Never released") { tv.log.contains("release up") }
        XCTAssertEqual(tv.log.filter { $0 == "release up" }.count, 1)
    }

    func testTheNetworkComingBackReconnectsAtOnce() async {
        let tv = await connected()
        // The real network watcher may speak first. Both words are given here.
        model.networkAvailabilityChanged(true)
        model.networkAvailabilityChanged(false)
        XCTAssertEqual(model.connectionState, .unavailable)
        let before = tv.log.filter { $0 == "connect" }.count + tvs.count
        model.networkAvailabilityChanged(true)
        await eventually("Never came back") {
            self.model.connectionState == .connected &&
                self.tvs.flatMap(\.log).filter { $0 == "connect" }.count + self.tvs.count > before
        }
    }
}

// MARK: Watch

final class WatchInboxTests: XCTestCase {
    func testARequestCountsOnceAndNotForLong() {
        var inbox = WatchInbox()
        let press = WatchEnvelope(sentAt: Date(timeIntervalSince1970: 100), request: .press("mute", tvID: "a"))
        XCTAssertEqual(inbox.check(press, now: Date(timeIntervalSince1970: 101)), .run)
        XCTAssertEqual(inbox.check(press, now: Date(timeIntervalSince1970: 102)), .repeated)
        let old = WatchEnvelope(sentAt: Date(timeIntervalSince1970: 100), request: .press("mute", tvID: "a"))
        XCTAssertEqual(inbox.check(old, now: Date(timeIntervalSince1970: 120)), .late)
        let question = WatchEnvelope(sentAt: Date(timeIntervalSince1970: 100), request: .refresh)
        XCTAssertEqual(inbox.check(question, now: Date(timeIntervalSince1970: 120)), .run)
        XCTAssertEqual(WatchWire.decode(WatchEnvelope.self, from: WatchWire.encode(press))?.id, press.id)
    }

    /// The second copy may not say "done" while the first one failed.
    @MainActor
    func testOlderNewsNeverReplacesNewerNews() {
        let start = Date(timeIntervalSince1970: 1_000)
        var news = WatchNews()
        XCTAssertTrue(news.accepts(start, now: start))
        XCTAssertTrue(news.accepts(start + 5, now: start + 5))
        XCTAssertFalse(news.accepts(start + 2, now: start + 6))
        XCTAssertTrue(news.accepts(start + 5, now: start + 6), "The same news may arrive twice")
        XCTAssertTrue(news.accepts(nil, now: start + 7), "An older iPhone app gives no time")
        // Still true after the Watch app was closed.
        var later = WatchNews(latest: news.latest)
        XCTAssertFalse(later.accepts(start + 2, now: start + 60))
    }

    func testAClockThatWasSetBackDoesNotStopTheNews() {
        let start = Date(timeIntervalSince1970: 100_000)
        var news = WatchNews(latest: start)
        XCTAssertTrue(news.accepts(start - 3_600, now: start - 3_599))
        XCTAssertFalse(news.accepts(start - 3_700, now: start - 3_598))
    }

    func testAnAnswerFromAnOlderIPhoneAppCanBeRead() throws {
        let old = try XCTUnwrap(WatchWire.decode(WatchReply.self, from: Data(#"{"snapshot":{"isPro":true,"apps":[]}}"#.utf8)))
        XCTAssertNil(old.madeAt)
        XCTAssertNotNil(WatchReply(snapshot: OrbitSnapshot()).madeAt)
    }

    func testARequestThatArrivesTwiceRunsOnceAndGetsTheSameAnswer() async {
        let desk = WatchDesk(), press = WatchEnvelope(request: .press("power", tvID: "a"))
        var runs = 0
        @MainActor @Sendable func work(_ request: WatchRequest) async -> WatchReply {
            runs += 1
            try? await Task.sleep(nanoseconds: 20_000_000)
            return WatchReply(snapshot: OrbitSnapshot(), problem: .noAnswer)
        }
        let first = Task { @MainActor in await desk.answer(press, by: work) }
        let second = Task { @MainActor in await desk.answer(press, by: work) }
        let during = await [first.value, second.value]
        let after = await desk.answer(press, by: work)
        XCTAssertEqual((during + [after]).map { $0?.problem }, [.noAnswer, .noAnswer, .noAnswer])
        XCTAssertEqual(runs, 1)

        let late = await desk.answer(WatchEnvelope(sentAt: .now - 60, request: .press("power", tvID: "a")), by: work)
        XCTAssertNil(late)
        XCTAssertEqual(runs, 1)
    }
}

// MARK: Brands

@MainActor
final class BrandStateTests: XCTestCase {
    private func json(_ text: String) -> Data { Data(text.utf8) }

    func testSoundAnswers() {
        XCTAssertEqual(TVSoundReader.volume("12"), 12)
        XCTAssertNil(TVSoundReader.volume("101"))
        XCTAssertNil(TVSoundReader.volume("loud"))
        XCTAssertEqual(TVSoundReader.muted("1"), true)
        XCTAssertEqual(TVSoundReader.muted("false"), false)
        XCTAssertNil(TVSoundReader.muted(nil))
    }

    func testSoundIsReadAndNeverAskedOutsideTheHome() async {
        let host = "10.9.8.7"
        let xml = "<s:Envelope xmlns:s=\"x\"><s:Body><u:R xmlns:u=\"y\"><CurrentVolume>17</CurrentVolume>" +
            "<CurrentMute>1</CurrentMute></u:R></s:Body></s:Envelope>"
        TVHTTPFixtureProtocol.install([.init(body: json(xml)), .init(body: json(xml))], host: host)
        defer { TVHTTPFixtureProtocol.remove(host: host) }
        var reader = TVSoundReader.samsung
        reader.http = VestelHTTP {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [TVHTTPFixtureProtocol.self]
            return configuration
        }
        let sound = await reader.read(host: host)
        XCTAssertEqual(sound.volume, 17)
        XCTAssertEqual(sound.muted, true)
        XCTAssertTrue(TVHTTPFixtureProtocol.requests(host: host).allSatisfy {
            $0.value(forHTTPHeaderField: "SOAPAction")?.contains("#Get") == true && $0.url?.port == 9_197
        })
        let outside = await reader.read(host: "8.8.8.8")
        XCTAssertNil(outside.volume)
    }

    func testPhilipsAnswers() {
        let sound = JointSpaceV1Wire.sound(json(#"{"muted":true,"current":18,"min":0,"max":60}"#))
        XCTAssertEqual(sound?.volume, 18)
        XCTAssertEqual(sound?.muted, true)
        XCTAssertNil(JointSpaceV1Wire.sound(json(#"{"muted":true,"current":90,"min":0,"max":60}"#)))
        XCTAssertNil(JointSpaceV1Wire.sound(json("[]")))
        XCTAssertEqual(JointSpaceV1Wire.currentSource(json(#"{"id":"hdmi1"}"#)), "hdmi1")
        XCTAssertNil(JointSpaceV1Wire.currentSource(json(#"{"id":""}"#)))
    }

    func testLGInputAndPlayback() {
        XCTAssertEqual(LGStateReducer.input(showing: "com.webos.app.hdmi2"), "HDMI_2")
        XCTAssertNil(LGStateReducer.input(showing: "com.webos.app.hdmi99"))
        XCTAssertNil(LGStateReducer.input(showing: "netflix"))

        var state = TVLiveState()
        for (json, expected) in [
            (#"{"foregroundAppInfo":[{"playState":"loaded"},{"playState":"playing"}]}"#, TVPlayback.playing),
            (#"{"foregroundAppInfo":[{"playState":"paused"}]}"#, .paused),
            (#"{"foregroundAppInfo":[]}"#, .stopped),
            // Something else leaves the last word standing.
            (#"{"foregroundAppInfo":"?"}"#, .stopped)
        ] {
            let payload = try! JSONSerialization.jsonObject(with: Data(json.utf8)) as! [String: Any]
            LGStateReducer.apply(.playback, payload: payload, to: &state)
            XCTAssertEqual(state.playback, expected, json)
        }
    }

    func testLGPointerKeepsUpAndLosesNothing() {
        for seed in 0..<100 {
            var random = SteadyRandom(state: UInt64(seed))
            var motion = LGPointerMotion()
            var wanted = 0.0
            var moved = 0
            for _ in 0..<50 {
                let dx = Double.random(in: -60...60, using: &random)
                wanted += dx
                motion.add(dx: dx, dy: 0)
                if Bool.random(using: &random), let step = motion.next() {
                    XCTAssertLessThanOrEqual(abs(step.dx), 100)
                    moved += step.dx
                }
            }
            while let step = motion.next() { moved += step.dx }
            XCTAssertLessThan(abs(wanted - Double(moved)), 1.001, "seed \(seed)")
        }
        var motion = LGPointerMotion()
        motion.add(dx: .nan, dy: .infinity)
        XCTAssertNil(motion.next())
        XCTAssertEqual(LGPointerMotion.message(dx: 3, dy: -4), "type:move\ndx:3\ndy:-4\ndown:0\n\n")
    }

    func testVizioSaysOnOrOffInsteadOfTheOtherOne() throws {
        func code(_ body: [String: Any]) -> [Int?] {
            let key = (body["KEYLIST"] as? [[String: Any]])?.first
            return [key?["CODESET"] as? Int, key?["CODE"] as? Int]
        }
        XCTAssertEqual(code(SmartCastWire.power(isOn: true)), [11, 0])
        XCTAssertEqual(code(SmartCastWire.power(isOn: false)), [11, 1])
        XCTAssertEqual(code(SmartCastWire.mute(isMuted: true)), [5, 2])
        XCTAssertEqual(code(SmartCastWire.mute(isMuted: false)), [5, 3])
    }

    func testVizioSettings() throws {
        func answer(_ item: String) throws -> SmartCastEnvelope {
            try SmartCastEnvelope(
                data: Data(#"{"STATUS":{"RESULT":"SUCCESS","DETAIL":""},"ITEMS":[\#(item)]}"#.utf8), statusCode: 200
            )
        }
        XCTAssertEqual(try answer(#"{"CNAME":"power_mode","VALUE":1}"#).isOn("power_mode"), true)
        XCTAssertEqual(try answer(#"{"CNAME":"power_mode","VALUE":0}"#).isOn("power_mode"), false)
        XCTAssertEqual(try answer(#"{"CNAME":"mute","VALUE":"Off"}"#).isOn("mute"), false)
        XCTAssertNil(try answer(#"{"CNAME":"mute","VALUE":"maybe"}"#).isOn("mute"))
        XCTAssertNil(try answer(#"{"CNAME":"bass","VALUE":1}"#).isOn("mute"))
        XCTAssertEqual(try answer(#"{"CNAME":"volume","VALUE":22}"#).number("volume"), 22)
    }

    func testAVestelTVIsWokenByTheAddressItIsKnownBy() {
        let known = TVDevice(id: "vestel-1c3f8a010203", name: "Daewoo", platform: .vestel, host: "192.0.2.4")
        XCTAssertEqual(known.wakeAddresses, ["1c:3f:8a:01:02:03"])
        let unknown = TVDevice(id: "vestel-192.0.2.4", name: "Daewoo", platform: .vestel, host: "192.0.2.4")
        XCTAssertEqual(unknown.wakeAddresses, [])
    }
}

// MARK: Voice

@MainActor
final class AndroidTVVoiceTests: XCTestCase {
    func testAllSoundArrivesInPiecesTheTVTakes() {
        for seed in 0..<80 {
            var random = SteadyRandom(state: UInt64(seed))
            var pieces: [Data] = []
            var ended = 0
            let stream = AndroidTVVoiceStream { pieces.append($0) } end: { ended += 1 }
            var spoken = Data()
            for _ in 0..<Int.random(in: 1...20, using: &random) {
                let sound = Data((0..<Int.random(in: 0...30_000, using: &random)).map { UInt8(truncatingIfNeeded: $0 &* 7 | 1) })
                spoken.append(sound)
                stream.send(sound)
            }
            stream.finish()
            stream.finish()
            XCTAssertEqual(ended, 1)
            XCTAssertFalse(stream.send(Data([1])))
            let heard = pieces.reduce(Data(), +)
            let expected = spoken.prefix(AndroidTVVoiceStream.longest)
            XCTAssertEqual(heard.prefix(expected.count), expected, "seed \(seed)")
            XCTAssertTrue(heard.dropFirst(expected.count).allSatisfy { $0 == 0 })
            XCTAssertTrue(pieces.allSatisfy {
                (AndroidTVVoiceStream.smallestPiece...AndroidTVVoiceStream.largestPiece).contains($0.count)
            }, "seed \(seed)")
        }
    }

    func testCancellingSendsNoMoreSoundAndALostTVIsNotTold() {
        var pieces = 0, ended = 0
        let cancelled = AndroidTVVoiceStream { _ in pieces += 1 } end: { ended += 1 }
        cancelled.send(Data(count: 100))
        cancelled.cancel()
        XCTAssertEqual([pieces, ended], [0, 1])
        let lost = AndroidTVVoiceStream { _ in pieces += 1 } end: { ended += 1 }
        lost.lost()
        lost.finish()
        XCTAssertEqual([pieces, ended], [0, 1])
    }

    func testTheIPhonesSoundBecomesTheTVs() throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let converter = try XCTUnwrap(AndroidTVVoiceConverter(from: format))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_800))
        buffer.frameLength = 4_800
        for index in 0..<4_800 { buffer.floatChannelData![0][index] = sinf(Float(index) * 0.05) * 0.5 }
        var bytes = 0
        for _ in 0..<10 { bytes += try XCTUnwrap(converter.convert(buffer)).count }
        // One second at 8 kHz and two bytes each, less what the filter holds back.
        XCTAssertEqual(Double(bytes), 16_000, accuracy: 800)
    }
}

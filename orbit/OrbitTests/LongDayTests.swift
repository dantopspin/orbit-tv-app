import XCTest
@testable import Orbit

/// The same number always gives the same day, so a failure can be repeated.
private struct Dice: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state ^ (state >> 29)
    }
}

/// A whole day with Orbit in a few seconds: switching TVs, losing Wi-Fi,
/// leaving the app, holding buttons, shortcuts, and TVs that hang up.
@MainActor
final class LongDayTests: XCTestCase {
    /// What really reached each TV, and what broke a rule.
    @MainActor
    private final class Diary {
        weak var model: AppModel?
        var dice: Dice
        var trouble = true
        var arrived: [String: Int] = [:]
        var wanted: [String: Int] = [:]
        var broken: [String] = []
        init(seed: UInt64) { dice = Dice(state: seed) }

        func chance(_ percent: Int) -> Bool { trouble && Int.random(in: 0..<100, using: &dice) < percent }
        func note(_ what: String, on device: TVDevice) {
            arrived["\(device.id) \(what)", default: 0] += 1
            if model?.currentDevice?.id != device.id { broken.append("\(what) reached \(device.id), which isn't selected") }
        }
    }

    @MainActor
    private final class MoodyTV: TVControlling {
        let device: TVDevice
        let events: AsyncStream<TVAdapterEvent>
        let say: AsyncStream<TVAdapterEvent>.Continuation
        private let diary: Diary
        private(set) var isOpen = false
        private(set) var held: Set<RemoteCommand> = []
        /// How often Orbit left, and whether a connection opened after that.
        private(set) var endings = 0
        private(set) var openedTooLate = false

        init(_ device: TVDevice, _ diary: Diary) {
            self.device = device
            self.diary = diary
            (events, say) = AsyncStream<TVAdapterEvent>.makeStream()
        }

        private func pause() async throws {
            if diary.chance(50) { try await Task.sleep(nanoseconds: 1_000_000) }
        }

        func connect() async throws -> TVConnectionInfo {
            let before = endings
            try await pause()
            if endings != before { openedTooLate = true }
            if diary.chance(15) { throw TVControlError.unreachable }
            // The system cancels a request by itself when the network changes.
            if diary.chance(5) { throw CancellationError() }
            isOpen = true
            return TVConnectionInfo(state: .connected, capabilities: [.volume, .power, .nativePressRelease], pairingRequirement: .none)
        }
        func disconnect() async { endings += 1; isOpen = false; held = []; say.finish() }
        func send(_ command: RemoteCommand) async throws {
            guard isOpen else { throw TVControlError.unreachable }
            diary.note(command.rawValue, on: device)
            try await pause()
            if diary.chance(5) { throw TVControlError.unreachable }
        }
        func beginPress(_ command: RemoteCommand) async throws {
            guard isOpen else { throw TVControlError.unreachable }
            if diary.model?.currentDevice?.id != device.id { diary.broken.append("held a button on \(device.id)") }
            held.insert(command)
            try await pause()
        }
        func endPress(_ command: RemoteCommand) async throws { held.remove(command); try await pause() }
        func send(text: String) async throws {}
        func apps() async throws -> [TVApp] { [] }
        func inputs() async throws -> [TVInput] { [] }
        func launch(app: TVApp) async throws {}
        func confirmLaunch() async throws {}
        func select(input: TVInput) async throws {}
    }

    private let keys = [
        AppSettings.Keys.savedDevices, AppSettings.Keys.selectedDeviceID, AppSettings.Keys.freeDeviceID,
        AppSettings.Keys.lastConnectedAt, AppSettings.Keys.lastReachedTV, AppSettings.Keys.pairedHistoryIDs
    ]
    private func clear() { keys.forEach(UserDefaults.standard.removeObject) }
    override func setUp() async throws { clear() }
    override func tearDown() async throws { clear() }

    /// The weekly long run asks for more days, and other ones.
    private func setting(_ name: String, or usual: Int) -> Int {
        ProcessInfo.processInfo.environment[name].flatMap(Int.init) ?? usual
    }

    func testEveryPressReachesTheChosenTVOnceAndNothingIsLeftBehind() async {
        let first = setting("ORBIT_STRESS_FIRST_DAY", or: 1), days = setting("ORBIT_STRESS_DAYS", or: 8)
        for day in first..<(first + max(1, days)) { await live(seed: UInt64(day)) }
    }

    private func live(seed: UInt64) async {
        let diary = Diary(seed: seed)
        let model = AppModel.offline { [OwnedPurchase(productID: "orbit.lifetime")] }
        diary.model = model
        var tvs: [MoodyTV] = []
        model.makeAdapter = { device, _ in
            let tv = MoodyTV(device, diary)
            tvs.append(tv)
            return tv
        }
        let homes = (1...3).map {
            TVDevice(id: "samsung-day-\($0)", name: "TV \($0)", platform: .samsung, host: "192.0.2.\($0)")
        }
        for home in homes { model.deviceStore.addOrUpdate(home) }
        await model.purchases.refreshEntitlements()
        model.connect()

        var tokens: [(RemoteCommand, UUID)] = []
        var shortcuts: [Task<Void, Never>] = []
        func want(_ command: RemoteCommand, on device: TVDevice?) {
            if let device { diary.wanted["\(device.id) \(command.rawValue)", default: 0] += 1 }
        }
        for _ in 0..<400 {
            switch Int.random(in: 0..<100, using: &diary.dice) {
            case 0..<45:
                let command = [RemoteCommand.up, .down, .volumeUp, .mute, .power, .digit1].randomElement(using: &diary.dice)!
                let device = model.currentDevice
                if model.send(command) { want(command, on: device) }
            case 45..<55:
                let press = ([RemoteCommand.up, .volumeUp].randomElement(using: &diary.dice)!, UUID())
                model.nativeHold(press.0, token: press.1, pressed: true)
                tokens.append(press)
            case 55..<65:
                if let press = tokens.popLast() { model.nativeHold(press.0, token: press.1, pressed: false) }
            case 65..<75: model.activate(homes.randomElement(using: &diary.dice)!)
            case 75..<80: model.networkAvailabilityChanged(diary.chance(50))
            case 80..<83: model.appDidEnterBackground()
            case 83..<87: model.appDidBecomeActive()
            case 87..<91: tvs.last?.say.yield(.disconnected(message: nil))
            case 91..<93:
                let gone = homes.randomElement(using: &diary.dice)!
                model.forget(gone)
                _ = model.select(gone)
            case 93..<97:
                if let device = model.currentDevice {
                    want(.pause, on: device)
                    shortcuts.append(Task { try? await model.runShortcut(.press(.pause, times: 1), deviceID: device.id) })
                }
            default: model.connectFromUserAction()
            }
            if Int.random(in: 0..<3, using: &diary.dice) == 0 { try? await Task.sleep(nanoseconds: 700_000) }
        }

        // Evening: everything works again, and the customer opens the remote.
        diary.trouble = false
        for press in tokens { model.nativeHold(press.0, token: press.1, pressed: false) }
        model.networkAvailabilityChanged(true)
        model.appDidBecomeActive()
        model.activate(homes[0])
        model.connectFromUserAction()
        /// Everything needed to understand a day that can't be repeated.
        func situation() -> String {
            let open = tvs.enumerated().filter(\.element.isOpen).map {
                "\($0.offset + 1): \($0.element.device.id), left \($0.element.endings) times, too late \($0.element.openedTooLate)"
            }
            return "\(model.connectionState), \(tvs.count) connections, open \(open)\n" + model.log.text(now: AppModel.uptime).suffix(1500)
        }
        func eventually(_ what: String, _ condition: () -> Bool) async {
            for _ in 0..<600 where !condition() { try? await Task.sleep(nanoseconds: 5_000_000) }
            XCTAssertTrue(condition(), "Day \(seed): \(what). \(situation())")
        }
        await eventually("never connected again, \(model.connectionState)") {
            model.connectionState == .connected && model.currentDevice?.id == homes[0].id
        }
        for task in shortcuts { await task.value }
        await eventually("presses still waiting") { model.commandInFlightCount == 0 }
        await eventually("not exactly one TV is connected") { tvs.filter(\.isOpen).count == 1 }
        XCTAssertEqual(tvs.last?.held, [], "Day \(seed): a button is still held")
        XCTAssertEqual(Set(diary.broken), [], "Day \(seed)")
        for (press, count) in diary.arrived {
            XCTAssertLessThanOrEqual(count, diary.wanted[press] ?? 0, "Day \(seed): \(press) arrived too often")
        }
        // It still listens, exactly once.
        let before = diary.arrived["\(homes[0].id) down"] ?? 0
        XCTAssertTrue(model.send(.down))
        await eventually("the remote no longer works") { diary.arrived["\(homes[0].id) down"] == before + 1 }

        let old = tvs.dropLast().map { tv in { [weak tv] in tv != nil } }
        tvs = [tvs.last!]
        await eventually("old connections stay in memory") { old.allSatisfy { !$0() } }
        homes.forEach(model.forget)
    }
}

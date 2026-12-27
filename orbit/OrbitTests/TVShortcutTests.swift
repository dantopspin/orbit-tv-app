import XCTest
@testable import Orbit

@MainActor
private final class ScriptedTV: TVControlling {
    let device = TVDevice(id: "tv", name: "Test TV", platform: .samsung, host: "192.0.2.9")
    var info = TVConnectionInfo(state: .connected, capabilities: [.appLaunching, .inputSelection], pairingRequirement: .none)
    var connectError: Error?
    var hangs = false
    var refusesApp = false
    private(set) var log: [String] = []

    func connect() async throws -> TVConnectionInfo {
        log.append("connect")
        if hangs { try await Task.sleep(nanoseconds: 60_000_000_000) }
        if let connectError { throw connectError }
        return info
    }
    func disconnect() async { log.append("disconnect") }
    func send(_ command: RemoteCommand) async throws { log.append(command.rawValue) }
    func send(text: String) async throws {}
    func apps() async throws -> [TVApp] { [] }
    func inputs() async throws -> [TVInput] { [] }
    func launch(app: TVApp) async throws { log.append("open \(app.id)") }
    func confirmLaunch() async throws {
        if refusesApp { throw TVControlError.rejected(status: nil, message: "No such app.") }
    }
    func select(input: TVInput) async throws { log.append("input \(input.id)") }
}

@MainActor
final class TVShortcutSessionTests: XCTestCase {
    private func run(_ action: TVShortcutAction, on tv: ScriptedTV, timeout: TimeInterval = 5) async throws {
        try await TVShortcutSession(timeout: timeout, settle: 0).run(action, on: tv.device) { tv }
    }

    private func failure(_ action: TVShortcutAction, on tv: ScriptedTV, timeout: TimeInterval = 5) async -> TVShortcutError? {
        do { try await run(action, on: tv, timeout: timeout); return nil } catch { return error as? TVShortcutError }
    }

    func testAPressIsDroppedWhenConnectingTookTooLong() async {
        let tv = ScriptedTV()
        do {
            try await TVShortcutSession(settle: 0).run(
                .press(.mute, times: 1), on: tv.device, latest: ProcessInfo.processInfo.systemUptime - 0.01
            ) { tv }
            XCTFail("A late press was sent")
        } catch {}
        XCTAssertFalse(tv.log.contains("mute"))
        XCTAssertEqual(tv.log.last, "disconnect")
    }

    func testPressesTheAskedNumberOfTimesThenLeaves() async throws {
        let tv = ScriptedTV()
        try await run(.press(.volumeUp, times: 3), on: tv)
        XCTAssertEqual(tv.log, ["connect", "volumeUp", "volumeUp", "volumeUp", "disconnect"])
    }

    func testPowerIsNeverPressedTwice() async throws {
        let tv = ScriptedTV()
        tv.info.state = .off
        try await run(.press(.power, times: 5), on: tv)
        XCTAssertEqual(tv.log, ["connect", "power", "disconnect"])
    }

    func testATVThatIsOffOnlyTakesPower() async {
        let tv = ScriptedTV()
        tv.info.state = .off
        let error = await failure(.press(.mute, times: 1), on: tv)
        XCTAssertEqual(error, .tvIsOff("Test TV"))
        XCTAssertEqual(tv.log, ["connect", "disconnect"])
    }

    func testNothingIsSentToATVThatWantsPairing() async {
        let tv = ScriptedTV()
        tv.info.pairingRequirement = .pin(length: 6, message: "")
        let error = await failure(.press(.mute, times: 1), on: tv)
        XCTAssertEqual(error, .notPaired("Test TV"))
        XCTAssertEqual(tv.log, ["connect", "disconnect"])
    }

    func testOpensAppsAndInputs() async throws {
        let tv = ScriptedTV()
        try await run(.open(TVApp(id: "yt", name: "YouTube")), on: tv)
        try await run(.select(TVInput(id: "hdmi2", name: "HDMI 2")), on: tv)
        XCTAssertEqual(tv.log, ["connect", "open yt", "disconnect", "connect", "input hdmi2", "disconnect"])
    }

    func testARefusedAppAndAMissingFeatureAreReported() async {
        let tv = ScriptedTV()
        tv.refusesApp = true
        let refused = await failure(.open(TVApp(id: "yt", name: "YouTube")), on: tv)
        XCTAssertEqual(refused, .refused("No such app."))
        tv.info.capabilities = []
        let unsupported = await failure(.open(TVApp(id: "yt", name: "YouTube")), on: tv)
        XCTAssertEqual(unsupported, .unsupported("Test TV"))
    }

    func testASilentTVIsGivenUpOn() async {
        let tv = ScriptedTV()
        tv.hangs = true
        let error = await failure(.press(.mute, times: 1), on: tv, timeout: 0.1)
        XCTAssertEqual(error, .unreachable("Test TV"))
        XCTAssertEqual(tv.log, ["connect", "disconnect"])
    }

    func testARefusedPairingAsksToOpenOrbit() async {
        let tv = ScriptedTV()
        tv.connectError = TVControlError.permissionDenied("blocked")
        let error = await failure(.press(.mute, times: 1), on: tv)
        XCTAssertEqual(error, .notPaired("Test TV"))
    }
}

final class TVShortcutTargetTests: XCTestCase {
    func testEveryShortcutButtonIsARealButton() {
        XCTAssertEqual(Set(TVButton.allCases.compactMap(\.command)), Set(RemoteCommand.allCases))
        XCTAssertEqual(TVButton.caseDisplayRepresentations.count, TVButton.allCases.count)
    }

    func testTargetsKeepTheirTVWhateverTheIDsContain() {
        let target = TVTargetID(deviceID: "samsung-uuid:1|2", targetID: "a\",b/ü")
        XCTAssertEqual(TVTargetID(target.text), target)
        XCTAssertNil(TVTargetID("nonsense"))
    }

    func testAppsAndInputsAreRememberedSeparately() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: #function))
        defaults.removePersistentDomain(forName: #function)
        let app = RemoteFavorite(kind: .app, targetID: "yt", name: "YouTube")
        let input = RemoteFavorite(kind: .input, targetID: "hdmi1", name: "HDMI 1")
        TVShortcutTargets.remember([app], kind: .app, for: "tv", defaults: defaults)
        TVShortcutTargets.remember([input], kind: .input, for: "tv", defaults: defaults)
        XCTAssertEqual(Set(TVShortcutTargets.all(defaults: defaults)["tv"] ?? []), [app, input])
        // A failed load must not empty the list.
        TVShortcutTargets.remember([], kind: .app, for: "tv", defaults: defaults)
        XCTAssertEqual(TVShortcutTargets.all(defaults: defaults)["tv"]?.count, 2)
        defaults.removePersistentDomain(forName: #function)
    }

    func testOnlyOpeningAppsIsPro() {
        XCTAssertNotNil(TVShortcutAction.open(TVApp(id: "a", name: "A")).proName)
        XCTAssertNil(TVShortcutAction.press(.mute, times: 1).proName)
        XCTAssertNil(TVShortcutAction.select(TVInput(id: "a", name: "A")).proName)
    }
}

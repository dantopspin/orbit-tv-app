import XCTest
@testable import Orbit

@MainActor
private final class LinkedTV: TVControlling {
    let device: TVDevice
    var sendError: Error?
    var isOpen = true
    var onSend: () async -> Void = {}
    private(set) var log: [String] = []

    init(_ device: TVDevice) { self.device = device }

    func connect() async throws -> TVConnectionInfo {
        log.append("connect")
        return TVConnectionInfo(state: .connected, capabilities: [], pairingRequirement: .none)
    }
    func disconnect() async { log.append("disconnect") }
    func send(_ command: RemoteCommand) async throws {
        await onSend()
        if let sendError { throw sendError }
        log.append(command.rawValue)
    }
    func send(text: String) async throws {}
    func apps() async throws -> [TVApp] { [] }
    func inputs() async throws -> [TVInput] { [] }
    func launch(app: TVApp) async throws {}
    func confirmLaunch() async throws {}
    func select(input: TVInput) async throws {}
}

/// Presses from a Watch or widget come in quick rows, so the connection stays
/// open between them.
@MainActor
final class StayingConnectedTests: XCTestCase {
    private let device = TVDevice(id: "tv", name: "Test TV", platform: .samsung, host: "192.0.2.9")
    private var made: [LinkedTV] = []

    private func press(
        _ command: RemoteCommand, _ session: TVShortcutSession, on device: TVDevice? = nil, stays: Bool = true
    ) async throws {
        let device = device ?? self.device
        try await session.run(.press(command, times: 1), on: device, staysConnected: { stays }) {
            let tv = LinkedTV(device)
            made.append(tv)
            return tv
        }
    }

    private func session(idle: TimeInterval = 5) -> TVShortcutSession {
        TVShortcutSession(timeout: 2, settle: 0, idleLimit: idle)
    }

    func testARowOfPressesUsesOneConnection() async throws {
        let session = session()
        for command in [RemoteCommand.up, .up, .select] { try await press(command, session) }
        XCTAssertEqual(made.map(\.log), [["connect", "up", "up", "select"]])
        XCTAssertTrue(session.isIdle)
        await session.close()
        XCTAssertEqual(made[0].log.last, "disconnect")
        XCTAssertFalse(session.isIdle)
    }

    func testItLeavesWhenNothingFollows() async throws {
        let session = session(idle: 0.1)
        try await press(.up, session)
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(made[0].log, ["connect", "up", "disconnect"])
        XCTAssertFalse(session.isIdle)
    }

    func testPowerDoesNotStayConnected() async throws {
        let session = session()
        try await press(.power, session)
        XCTAssertEqual(made[0].log, ["connect", "power", "disconnect"])
    }

    func testWithOrbitOnScreenItLeavesAtOnce() async throws {
        let session = session()
        try await press(.up, session, stays: false)
        XCTAssertEqual(made[0].log, ["connect", "up", "disconnect"])
    }

    func testAnotherTVGetsItsOwnConnection() async throws {
        let session = session()
        try await press(.up, session)
        let other = TVDevice(id: "other", name: "Other", platform: .samsung, host: "192.0.2.10")
        try await press(.down, session, on: other)
        XCTAssertEqual(made.map(\.log), [["connect", "up", "disconnect"], ["connect", "down"]])
        await session.close()
    }

    func testADroppedConnectionIsMadeAgain() async throws {
        let session = session()
        try await press(.up, session)
        made[0].isOpen = false
        try await press(.down, session)
        XCTAssertEqual(made.map(\.log), [["connect", "up", "disconnect"], ["connect", "down"]])
        await session.close()
    }

    /// The first press may have arrived. A second would turn the TV back on.
    func testAPressThatMayHaveArrivedIsReportedNotRepeated() async throws {
        for command in [RemoteCommand.power, .mute, .channelUp] {
            made = []
            let session = session()
            try await press(.up, session)
            made[0].sendError = TVControlError.unreachable
            do {
                try await press(command, session)
                XCTFail("\(command) should fail")
            } catch {
                XCTAssertEqual(error as? TVShortcutError, .unreachable("Test TV"))
            }
            XCTAssertEqual(made.count, 1, "\(command)")
        }
    }

    /// The TV was removed, or needs Pro now, in the middle of a press.
    func testAConnectionTakenAwayIsNotOpenedAgain() async throws {
        let session = session()
        try await press(.up, session)
        let tv = made[0]
        tv.onSend = { await session.close(for: "tv") }
        do {
            try await session.run(.press(.down, times: 5), on: device, staysConnected: { true }) {
                let another = LinkedTV(device)
                made.append(another)
                return another
            }
            XCTFail("The press should fail")
        } catch {
            XCTAssertEqual(error as? TVShortcutError, .unreachable("Test TV"))
        }
        XCTAssertEqual(made.count, 1)
        // The press that was already on its way, and none after it.
        XCTAssertEqual(tv.log, ["connect", "up", "disconnect", "down"])
    }

    func testARefusalIsNotTriedAgain() async throws {
        let session = session()
        try await press(.up, session)
        made[0].sendError = TVControlError.rejected(status: nil, message: "No.")
        do {
            try await press(.down, session)
            XCTFail("The press should fail")
        } catch {
            XCTAssertEqual(error as? TVShortcutError, .refused("No."))
        }
        XCTAssertEqual(made.count, 1)
    }
}

@MainActor
final class CompanionTests: XCTestCase {
    func testWatchMessagesSurviveTheTrip() {
        let app = OrbitSnapshot.App(id: "a\"|/ü", name: "Ünï")
        for request in [WatchRequest.refresh, .press("volumeUp", tvID: "samsung-1"), .open(app, tvID: "samsung-1")] {
            XCTAssertEqual(WatchWire.decode(WatchRequest.self, from: WatchWire.encode(request)), request)
        }
        let reply = WatchReply(
            snapshot: OrbitSnapshot(tvID: "t", tvName: "TV", isPro: true, apps: [app]), problem: .other, message: "No."
        )
        XCTAssertEqual(WatchWire.decode(WatchReply.self, from: WatchWire.encode(reply)), reply)
        XCTAssertNil(WatchWire.decode(WatchRequest.self, from: Data("nonsense".utf8)))
    }

    func testAppsAreOnlyOfferedWithPro() {
        var snapshot = OrbitSnapshot(tvID: "t", tvName: "TV", isPro: false, apps: [.init(id: "yt", name: "YouTube")])
        XCTAssertTrue(snapshot.favoriteApps.isEmpty)
        snapshot.isPro = true
        XCTAssertEqual(snapshot.favoriteApps.map(\.name), ["YouTube"])
    }

    func testButtonsATVDoesNotHaveAreMarked() throws {
        // As on a Vestel TV: no Power, and no Play or Pause.
        let missing = AppModel.missingButtons([.directionalNavigation, .volume, .mute])
        let snapshot = OrbitSnapshot(tvID: "t", tvName: "TV", missingButtons: missing)
        for button in ["power", "play", "pause", "rewind", "fastForward"] { XCTAssertFalse(snapshot.has(button), button) }
        for button in ["volumeUp", "volumeDown", "mute", "up", "home"] { XCTAssertTrue(snapshot.has(button), button) }

        XCTAssertNil(AppModel.missingButtons([.power, .volume, .mute, .playback]))
        XCTAssertNil(AppModel.missingButtons([]), "Nothing known: keep every button")

        let older = Data(#"{"tvID":"t","tvName":"TV","isPro":false,"apps":[]}"#.utf8)
        XCTAssertTrue(try JSONDecoder().decode(OrbitSnapshot.self, from: older).has("power"))
    }

    func testWidgetsShareASnapshotAndAProblem() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: #function))
        defaults.removePersistentDomain(forName: #function)
        defer { defaults.removePersistentDomain(forName: #function) }
        let store = OrbitSharedStore(defaults: defaults)
        XCTAssertEqual(store.snapshot, OrbitSnapshot())
        store.snapshot = OrbitSnapshot(tvID: "t", tvName: "Den")
        store.problem = .init(text: "No answer", date: Date(timeIntervalSince1970: 1))
        XCTAssertEqual(OrbitSharedStore(defaults: defaults).snapshot.tvName, "Den")
        XCTAssertEqual(store.problem?.text, "No answer")
        store.problem = nil
        XCTAssertNil(store.problem)
    }

    func testEveryButtonInTheWidgetsAndOnTheWatchIsReal() {
        let used = [
            "power", "mute", "volumeUp", "volumeDown", "back", "home", "play", "pause",
            "up", "down", "left", "right", "select", "rewind", "fastForward"
        ]
        for button in used { XCTAssertNotNil(RemoteCommand(rawValue: button), button) }
    }

    func testProblemsAreExplained() {
        XCTAssertEqual(AppModel.widgetText(for: TVShortcutError.unreachable("TV")), "No answer")
        XCTAssertEqual(AppModel.widgetText(for: TVShortcutError.notPaired("TV")), "Open Orbit")
        XCTAssertEqual(AppModel.widgetText(for: TVShortcutError.refused("No.")), "Didn’t work")

        let snapshot = OrbitSnapshot()
        XCTAssertEqual(AppModel.watchReply(for: TVShortcutError.noTV, snapshot: snapshot).problem, .noTV)
        XCTAssertEqual(AppModel.watchReply(for: TVShortcutError.tvIsOff("TV"), snapshot: snapshot).problem, .noAnswer)
        let other = AppModel.watchReply(for: TVShortcutError.notPaired("TV"), snapshot: snapshot)
        XCTAssertEqual(other.problem, .other)
        XCTAssertEqual(other.message, "Open Orbit and connect to TV first.")
    }

    /// The version is set in one place for all three apps. A second one would
    /// make them differ, whatever way the app is built.
    func testTheVersionIsSetOnce() throws {
        let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Orbit.xcodeproj/project.pbxproj")
        guard let text = try? String(contentsOf: project, encoding: .utf8) else {
            throw XCTSkip("The project isn't next to these tests.")
        }
        for key in ["MARKETING_VERSION", "CURRENT_PROJECT_VERSION"] {
            let values = text.components(separatedBy: .newlines).filter { $0.contains("\(key) = ") }
                .map { $0.trimmingCharacters(in: .whitespaces) }
            XCTAssertFalse(values.isEmpty)
            XCTAssertEqual(Set(values).count, 1, "\(values)")
        }
    }

    /// The App Store turns the update down if these differ. Only the finished
    /// app can be checked. For a build without tests: check-package.sh.
    func testWidgetsAndWatchAppCarryTheAppsVersion() throws {
        try XCTSkipUnless(Bundle.main.bundleIdentifier == "com.dantopspin.orbitremote", "These tests don't run inside Orbit.")
        let plugIns = try XCTUnwrap(Bundle.main.builtInPlugInsURL)
        let inside = [
            plugIns.appendingPathComponent("OrbitWidgets.appex"),
            Bundle.main.bundleURL.appendingPathComponent("Watch/OrbitWatch.app")
        ]
        for url in inside {
            let info = try XCTUnwrap(Bundle(url: url)?.infoDictionary, url.lastPathComponent)
            for key in ["CFBundleShortVersionString", "CFBundleVersion"] {
                XCTAssertEqual(info[key] as? String, Bundle.main.infoDictionary?[key] as? String)
            }
        }
    }

    func testBetaBrandsAreTheNewOnes() {
        let beta = TVPlatform.allCases.filter(\.isBeta)
        XCTAssertEqual(Set(beta), [.vizio, .philips, .vestel, .panasonic])
        XCTAssertTrue(beta.allSatisfy(TVPlatformAvailability.isEnabled))
    }
}

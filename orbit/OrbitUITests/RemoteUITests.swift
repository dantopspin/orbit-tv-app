import XCTest

/// Real touches on the real app, connected over the real protocol to pretend
/// Android TVs. Each test checks what arrived at which TV, not what the app shows.
///
/// The TVs live in this process on the simulator's own machine, so nothing
/// here says how an actual TV behaves.
@MainActor
final class RemoteUITests: XCTestCase {
    /// What a key's finger did, as Android TV numbers it.
    private enum Finger { static let down: UInt8 = 1, up: UInt8 = 2, tap: UInt8 = 3 }
    private enum Key {
        static let home: UInt8 = 3, back: UInt8 = 4, up: UInt8 = 19, down: UInt8 = 20, left: UInt8 = 21
        static let right: UInt8 = 22, ok: UInt8 = 23, volumeUp: UInt8 = 24
    }

    private let app = XCUIApplication()

    // MARK: Setting up

    /// Starts the TVs and opens the app with all of them saved and the first one chosen.
    private func open(tvs count: Int = 1, isPro: Bool = true, swipe: Bool = false) throws -> [FakeAndroidBox] {
        continueAfterFailure = false
        var boxes: [FakeAndroidBox] = []
        for host in ["127.0.0.1", "::1"].prefix(count) {
            let box = try FakeAndroidBox(.init(isPaired: true), isAnotherBox: true)
            let started = expectation(description: "The TV at \(host) is on")
            Task { @MainActor in
                do { try await box.start(on: .init(host), remotePort: 6466, pairingPort: 6467) } catch { XCTFail("\(error)") }
                started.fulfill()
            }
            wait(for: [started], timeout: 25)
            boxes.append(box)
        }
        addTeardownBlock { @MainActor [app] in
            app.terminate()
            boxes.forEach { $0.stop() }
        }

        let saved: [[String: Any]] = try boxes.enumerated().map { index, box in
            ["id": try box.deviceID, "name": Self.names[index], "platform": "androidTV",
             "host": index == 0 ? "127.0.0.1" : "::1", "capabilities": [String]()]
        }
        let remote: [String: Any] = [
            "defaultMode": swipe ? "touchpad" : "dpad", "showInput": true, "showPlayback": true,
            "showKeyboard": true, "showApps": true
        ]
        // These win over what an earlier test left in the app.
        let settings = [
            "orbit.onboardingCompleted": "YES", "orbit.postPairingPaywallShown": "YES",
            "orbit.premiumOverride": isPro ? "YES" : "NO",
            "orbit.savedDevices": try plist(saved), "orbit.remoteCustomization": try plist(remote),
            "orbit.selectedDeviceID": try boxes[0].deviceID, "orbit.freeDeviceID": try boxes[0].deviceID
        ]
        app.launchArguments = settings.flatMap { ["-\($0.key)", $0.value] }
        app.launch()
        waitUntilConnected(to: 0)
        return boxes
    }

    private static let names = ["Living Room TV", "Bedroom TV"]

    private func plist(_ value: Any) throws -> String {
        "<" + (try JSONSerialization.data(withJSONObject: value)).map { String(format: "%02x", $0) }.joined() + ">"
    }

    private func waitUntilConnected(to index: Int, file: StaticString = #filePath, line: UInt = #line) {
        let header = app.buttons.matching(NSPredicate(format: "label == %@ AND value == 'Connected'", Self.names[index])).firstMatch
        XCTAssertTrue(header.waitForExistence(timeout: 30), "Never connected\n\(app.debugDescription)", file: file, line: line)
    }

    /// The TVs are served by the same thread that waits here.
    private func eventually(
        _ what: String, within seconds: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line,
        _ condition: () -> Bool
    ) {
        let end = Date(timeIntervalSinceNow: seconds)
        while !condition(), Date() < end { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05)) }
        XCTAssertTrue(condition(), what, file: file, line: line)
    }

    /// Waits for the expected keys, then a little longer for any that shouldn't come.
    private func expect(
        _ keys: [[UInt8]], at box: FakeAndroidBox, file: StaticString = #filePath, line: UInt = #line
    ) {
        eventually("The TV got \(box.keys) instead of \(keys)", file: file, line: line) { box.keys.count >= keys.count }
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.8))
        XCTAssertEqual(box.keys, keys, file: file, line: line)
    }

    /// A place on the arrow pad. Its quarters share one middle, so they are
    /// found by their distance from OK.
    private func arrow(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate {
        let ok = app.buttons["OK"]
        let distance = ok.frame.width / 2 + 38
        return ok.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5)).withOffset(.init(dx: x * distance, dy: y * distance))
    }

    private func tapUp() { arrow(0, -1).tap() }

    // MARK: Buttons

    func testEveryTapIsOneKeyInTheRightOrder() throws {
        let tv = try open()[0]
        tapUp()
        arrow(0, 1).tap()
        arrow(-1, 0).tap()
        arrow(1, 0).tap()
        app.buttons["OK"].tap()
        app.buttons["Back"].tap()
        app.buttons["Home"].tap()
        expect([Key.up, Key.down, Key.left, Key.right, Key.ok, Key.back, Key.home].map { [$0, Finger.tap] }, at: tv)
    }

    func testFiveQuickVolumeTapsAreFiveKeys() throws {
        let tv = try open()[0]
        app.buttons["Volume Up"].tap(withNumberOfTaps: 5, numberOfTouches: 1)
        expect(Array(repeating: [Key.volumeUp, Finger.tap], count: 5), at: tv)
    }

    func testAHeldButtonGoesDownOnceAndComesUpOnce() throws {
        let tv = try open()[0]
        app.buttons["Volume Up"].press(forDuration: 1.5)
        let held = [[Key.volumeUp, Finger.tap], [Key.volumeUp, Finger.down], [Key.volumeUp, Finger.up]]
        expect(held, at: tv)

        // Sliding off lets go, and presses nothing it slides over.
        let button = app.buttons["Volume Up"].coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5))
        button.press(forDuration: 1.2, thenDragTo: button.withOffset(.init(dx: 0, dy: 150)))
        expect(held + held, at: tv)
    }

    /// The TV goes away while a finger is on the button. The next connection
    /// gets neither the hold nor its release.
    func testAHoldEndsWithItsConnection() throws {
        let tv = try open()[0]
        var atTheDrop: [[UInt8]]?
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            MainActor.assumeIsolated {
                atTheDrop = tv.keys
                tv.dropConnections()
            }
        }
        app.buttons["Volume Up"].press(forDuration: 5)
        let started = [[Key.volumeUp, Finger.tap], [Key.volumeUp, Finger.down]]
        XCTAssertEqual(atTheDrop, started, "The connection didn't end during the hold")
        eventually("Never came back", within: 30) { tv.remoteConnections == 2 }
        waitUntilConnected(to: 0)
        tapUp()
        expect(started + [[Key.up, Finger.tap]], at: tv)
    }

    // MARK: Swipe

    func testSwipesMoveAndOnlyTapsSelect() throws {
        let tv = try open(swipe: true)[0]
        let pad = app.descendants(matching: .any)["TV touchpad"].firstMatch
        XCTAssertTrue(pad.waitForExistence(timeout: 5))
        let middle = pad.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5))

        // Short, so the finger barely leaves the place where a tap would count.
        middle.press(forDuration: 0.02, thenDragTo: middle.withOffset(.init(dx: 30, dy: 0)))
        eventually("The short swipe did nothing") { !tv.keys.isEmpty }
        middle.press(forDuration: 0.02, thenDragTo: middle.withOffset(.init(dx: 120, dy: 20)))
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.8))
        XCTAssertEqual(Set(tv.keys.map(\.first)), [Key.right], "\(tv.keys)")

        let before = tv.keys
        middle.tap()
        expect(before + [[Key.ok, Finger.tap]], at: tv)
    }

    // MARK: Which TV

    func testAfterSwitchingOnlyTheNewTVGetsKeys() throws {
        let tvs = try open(tvs: 2)
        tapUp()
        expect([[Key.up, Finger.tap]], at: tvs[0])
        chooseSecondTV()
        waitUntilConnected(to: 1)
        arrow(0, 1).tap()
        expect([[Key.down, Finger.tap]], at: tvs[1])
        XCTAssertEqual(tvs[0].keys, [[Key.up, Finger.tap]])
    }

    func testFreeControlsOneTVAndOpensNoApps() throws {
        let tvs = try open(tvs: 2, isPro: false)
        app.buttons["Apps"].tap()
        let paywall = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Restore Purchases'")).firstMatch
        XCTAssertTrue(paywall.waitForExistence(timeout: 10), "Apps opened without Pro")
        XCTAssertEqual(tvs[0].appsAsked, 0)

        app.terminate()
        app.launch()
        waitUntilConnected(to: 0)
        chooseSecondTV()
        XCTAssertTrue(paywall.waitForExistence(timeout: 10), "The second TV was opened without Pro")
        XCTAssertEqual(tvs[1].remoteConnections, 0)
        XCTAssertEqual(tvs[1].keys, [])
    }

    private func chooseSecondTV() {
        app.buttons[Self.names[0]].firstMatch.tap()
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", Self.names[1])).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
    }

    // MARK: Text, apps and inputs

    func testTextAnAppAndAnInputArriveOnce() throws {
        let tv = try open()[0]
        tv.openTextField(app: 5, field: 3)
        app.buttons["Keyboard"].tap()
        let field = app.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("orbit")
        // The keyboard has a Send key too.
        app.navigationBars.buttons["Send"].tap()
        eventually("The text never came") { !tv.typed.isEmpty }
        XCTAssertEqual(tv.typed.count, 1)
        XCTAssertTrue(String(decoding: tv.typed[0], as: UTF8.self).contains("orbit"))
        app.buttons["Done"].firstMatch.tap()

        app.buttons["Apps"].tap()
        let youTube = app.buttons["YouTube"].firstMatch
        XCTAssertTrue(youTube.waitForExistence(timeout: 10))
        youTube.tap()
        eventually("The app never opened") { tv.appsAsked > 0 }
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.8))
        XCTAssertEqual(tv.appsAsked, 1)
        XCTAssertEqual(tv.keys, [], "Text or an app also pressed a key")

        // Choosing an app closes its list.
        eventually("The list stayed open") { !youTube.exists }
        app.buttons["Apps"].firstMatch.tap()
        let inputs = app.buttons["Inputs"].firstMatch
        XCTAssertTrue(inputs.waitForExistence(timeout: 10))
        inputs.tap()
        let hdmi = app.buttons["HDMI 1"].firstMatch
        XCTAssertTrue(hdmi.waitForExistence(timeout: 10))
        hdmi.tap()
        // The first byte of key 243.
        expect([[0xf3, Finger.tap]], at: tv)
    }

    // MARK: Leaving and coming back

    func testComingBackConnectsAgainWithoutPressingAnything() throws {
        let tv = try open()[0]
        tapUp()
        expect([[Key.up, Finger.tap]], at: tv)
        XCUIDevice.shared.press(.home)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 3))
        app.activate()
        waitUntilConnected(to: 0)
        arrow(0, 1).tap()
        expect([[Key.up, Finger.tap], [Key.down, Finger.tap]], at: tv)
    }
}

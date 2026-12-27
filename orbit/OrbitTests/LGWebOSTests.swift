import XCTest
@testable import Orbit

/// Situations found by running Orbit against a pretend LG TV.
final class LGWebOSTests: XCTestCase {
    private func parse(_ type: String, error: String? = nil, payload: [String: Any] = [:]) -> LGRegistrationEvent {
        var root: [String: Any] = ["id": "register_0", "type": type, "payload": payload]
        root["error"] = error
        return .parse(root)
    }

    /// A TV that is starting refuses pairings it accepts moments later.
    func testPassingRefusalIsNotALostPairing() {
        XCTAssertEqual(parse("error", error: "400 prevent registering your device with TV"), .busy)
        XCTAssertEqual(parse("error", error: "403 too many pairing requests"), .busy)
        XCTAssertEqual(parse("error", error: "403 User denied access"), .denied(authorizationFailure: true))
        XCTAssertEqual(parse("error", error: "401 insufficient permissions"), .denied(authorizationFailure: true))
        XCTAssertEqual(parse("error", error: "500 Application error"), .denied(authorizationFailure: false))
    }

    func testAcceptedWithoutRepeatingTheKey() {
        XCTAssertEqual(parse("registered"), .registered(nil))
        XCTAssertEqual(parse("registered", payload: ["client-key": "abc"]), .registered("abc"))
        XCTAssertEqual(
            parse("registered", payload: ["client-key": String(repeating: "a", count: 4097)]),
            .denied(authorizationFailure: false)
        )
    }

    func testTurningOffIsNoticedWhileTheTVStillSaysActive() {
        for step in ["Request Power Off", "Request Active Standby", "Prepare Suspend"] {
            var state = TVLiveState()
            LGStateReducer.apply(.power, payload: ["state": "Active", "processing": step], to: &state)
            XCTAssertEqual(state.powerState, .off, step)
        }
        var state = TVLiveState()
        LGStateReducer.apply(.power, payload: ["state": "Active", "processing": "Request Screen Saver"], to: &state)
        XCTAssertEqual(state.powerState, .connected)
    }

    @MainActor
    func testClosingAfterTurningOffIsExplained() {
        let off = LGWebOSAdapter.closeMessage("lost", turnedOffAt: 100, now: 101)
        XCTAssertEqual(off?.contains("turning off"), true)
        XCTAssertEqual(LGWebOSAdapter.closeMessage("lost", turnedOffAt: 100, now: 130), "lost")
        XCTAssertEqual(LGWebOSAdapter.closeMessage("lost", turnedOffAt: nil, now: 101), "lost")
    }
}


import XCTest
@testable import Orbit

/// Where a connection stopped, and how sure Orbit is about it.
final class ConnectionReportTests: XCTestCase {
    func testEveryProblemStopsAtItsOwnStep() {
        typealias Failure = TVConnectionReport.Failure
        let known: [(TVConnectionProblem, Failure)] = [
            (.localNetworkOff, Failure(stage: .permission, isConfirmed: true)),
            (.noNetwork, Failure(stage: .network, isConfirmed: true)),
            (.unreachable, Failure(stage: .network, isConfirmed: false)),
            (.asleep, Failure(stage: .network, isConfirmed: false)),
            (.otherDevice, Failure(stage: .identity, isConfirmed: true)),
            (.notReady, Failure(stage: .negotiation, isConfirmed: true)),
            (.incompatible, Failure(stage: .negotiation, isConfirmed: true)),
            (.notAllowed, Failure(stage: .pairing, isConfirmed: true))
        ]
        for (problem, failure) in known {
            XCTAssertEqual(TVConnectionReport.failure(for: problem, after: nil), failure, problem.rawValue)
        }
        // Silence after a proven step points at the next one.
        XCTAssertEqual(
            TVConnectionReport.failure(for: .unreachable, after: .identity), Failure(stage: .negotiation, isConfirmed: false)
        )
    }

    func testStepsOnlyGoForwardAndAreTimedOnce() {
        var report = TVConnectionReport(platform: .samsung, at: 10)
        report.reach(.network, at: 10.2)
        report.reach(.identity, at: 10.25)
        report.reach(.network, at: 11)
        XCTAssertEqual(report.reached, .identity)
        XCTAssertEqual(report.durations, [.network: 200, .identity: 50])
        XCTAssertTrue(report.text.contains("3. Reaching the TV: OK, 200 ms"))
        XCTAssertTrue(report.text.contains("5. Talking to its remote service: not reached"))
    }

    func testAGuessGivesWayToProofButNotTheOtherWayRound() {
        var report = TVConnectionReport(platform: .androidTV, at: 0)
        report.fail(.unreachable)
        XCTAssertEqual(report.failure?.isConfirmed, false)
        XCTAssertTrue(report.text.contains("Reaching the TV: no answer, reason not known"))
        report.fail(.localNetworkOff)
        XCTAssertEqual(report.failure, .init(stage: .permission, isConfirmed: true))
        report.fail(.unreachable)
        report.reach(.connected, at: 1)
        XCTAssertEqual(report.failure, .init(stage: .permission, isConfirmed: true))
        XCTAssertNil(report.reached)
    }

    func testWaitingForACodeIsNotAFailure() {
        var report = TVConnectionReport(platform: .vizio, at: 0)
        report.waitForCode(at: 1)
        XCTAssertNil(report.failure)
        XCTAssertTrue(report.text.contains("6. Permission from the TV: waiting for the code"))
        report.reach(.connected, at: 9)
        XCTAssertFalse(report.isWaitingForCode)
        XCTAssertTrue(report.text.contains("8. Connected: OK"))
    }

    func testALossAfterConnectingIsNotCalledAFailedConnection() {
        var report = TVConnectionReport(platform: .lgWebOS, at: 0)
        report.reach(.connected, at: 1)
        report.fail(.unreachable)
        XCTAssertTrue(report.text.contains("8. Connected: OK, but the connection ended later"))
        XCTAssertNil(report.advice)
    }

    func testAdviceIsAboutTheRightStepAndBrand() {
        func advice(_ platform: TVPlatform, _ problem: TVConnectionProblem) -> String {
            var report = TVConnectionReport(platform: platform, at: 0)
            report.fail(problem)
            return report.advice ?? ""
        }
        XCTAssertTrue(advice(.samsung, .notAllowed).contains("Device Connection Manager"))
        XCTAssertTrue(advice(.androidTV, .notReady).contains("Android TV Remote Service"))
        XCTAssertTrue(advice(.panasonic, .notAllowed).contains("TV Remote App Settings"))
        XCTAssertTrue(advice(.vestel, .notReady).contains("Virtual Remote"))
        XCTAssertTrue(advice(.samsung, .localNetworkOff).contains("iPhone"))
        for platform in TVPlatform.allCases {
            for problem in [TVConnectionProblem.notReady, .notAllowed, .unreachable, .otherDevice] {
                XCTAssertFalse(advice(platform, problem).isEmpty)
            }
        }
    }
}

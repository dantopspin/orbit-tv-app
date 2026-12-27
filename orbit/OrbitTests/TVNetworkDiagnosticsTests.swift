import Network
import XCTest
@testable import Orbit

// SIMULATED tests: classification logic exercised with injected port
// findings. No network is touched and no real device is involved —
// real-device validation of discovery happens separately, on hardware.

final class TVNetworkDiagnosticsTests: XCTestCase {
    private func classify(
        openPorts: [UInt16],
        openKinds: [TVServiceKind],
        legacyCount: Int = 0,
        deviceIsOn: Bool = false
    ) -> TVDiagnosticsReport {
        TVNetworkDiagnostics.classify(
            host: "192.168.1.24",
            openPorts: openPorts,
            openKinds: openKinds,
            probedPortCount: TVNetworkDiagnostics.servicePorts.count,
            legacyAndroidTVServices: legacyCount,
            deviceIsOn: deviceIsOn
        )
    }

    func testPortalPortIsUnsupportedAndNamesNoMaker() {
        let report = classify(
            openPorts: [1925],
            openKinds: [.tvPortal]
        )

        XCTAssertEqual(report.openFindings.count, 1)
        // Different makers use this port, so the answer proves none of them.
        for maker in ["Vestel", "Daewoo", "JVC", "Philips"] {
            XCTAssertFalse(report.headline.contains(maker), report.headline)
        }
        XCTAssertNotNil(report.detail)
    }

    func testRokuProducesNotSupportedHeadline() {
        let report = classify(
            openPorts: [8060],
            openKinds: [.rokuECP]
        )

        XCTAssertTrue(report.headline.contains("Roku"))
        XCTAssertTrue(report.headline.contains("can’t control"))
        XCTAssertNotNil(report.detail)
    }

    func testFireTVProducesNotSupportedHeadline() {
        let report = classify(
            openPorts: [8080],
            openKinds: [.fireTV]
        )

        XCTAssertTrue(report.headline.contains("Fire TV"))
        XCTAssertTrue(report.headline.contains("can’t control"))
    }

    func testAndroidTVPortsProduceRetryHeadline() {
        let report = classify(
            openPorts: [6466, 6467],
            openKinds: [.androidTVRemote, .androidTVPairing]
        )

        XCTAssertTrue(
            report.headline.contains("Android TV"),
            "Expected Android TV in headline, got: \(report.headline)"
        )
        XCTAssertTrue(
            report.headline.contains("try connecting again"),
            "Expected retry guidance in headline"
        )
    }

    func testSamsungPortsProducePairingFailedHeadline() {
        let report = classify(
            openPorts: [8002],
            openKinds: [.samsungTizen]
        )

        XCTAssertTrue(report.headline.contains("Samsung"))
        XCTAssertTrue(report.headline.contains("couldn’t complete pairing"))
    }

    func testLGPortsProducePairingFailedHeadline() {
        let report = classify(
            openPorts: [3001],
            openKinds: [.lgWebOS]
        )

        XCTAssertTrue(report.headline.contains("LG webOS"))
        XCTAssertTrue(report.headline.contains("couldn’t complete pairing"))
    }

    func testADBOnlySaysTheRemoteServiceIsNotRunning() {
        let report = classify(
            openPorts: [5555],
            openKinds: [.androidADB]
        )

        XCTAssertTrue(report.headline.contains("remote service isn’t running"))
        XCTAssertNotNil(report.detail)
    }

    func testAnOlderBoxElsewhereDoesNotHideAWrongAddress() {
        let on = classify(openPorts: [], openKinds: [], legacyCount: 1, deviceIsOn: true)
        XCTAssertTrue(on.headline.contains("older Android TV remote service"))

        let silent = classify(openPorts: [], openKinds: [], legacyCount: 1)
        XCTAssertTrue(silent.headline.contains("No TV services answered"))
        XCTAssertEqual(silent.legacyAndroidTVServices, 1)
    }

    func testNothingOpenProducesNoAnswerHeadline() {
        let report = classify(
            openPorts: [],
            openKinds: [],
            legacyCount: 0
        )

        XCTAssertTrue(report.headline.contains("No TV services answered"))
        XCTAssertTrue(
            report.headline.contains("same Wi-Fi")
        )
        XCTAssertTrue(report.openFindings.isEmpty)
    }

    func testDeviceWithEveryPortClosedIsNotCalledOffOrABrand() {
        let report = classify(openPorts: [], openKinds: [], deviceIsOn: true)

        XCTAssertTrue(report.headline.contains("A device is on"), report.headline)
        XCTAssertTrue(report.headline.contains("If it’s an Android TV box"), report.headline)
        XCTAssertNotNil(report.detail)
    }

    func testClosedPortMeansOnAndOpenPortDoesNot() async throws {
        let listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { $0.cancel() }
        listener.start(queue: .main)
        for _ in 0..<200 where (listener.port?.rawValue ?? 0) == 0 {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        let port = try XCTUnwrap(listener.port?.rawValue)

        let whileOpen = await LocalTCPProbe.refuses(host: "127.0.0.1", port: port, timeout: 2)
        XCTAssertFalse(whileOpen)

        listener.cancel()
        try await Task.sleep(nanoseconds: 200_000_000)
        let whenClosed = await LocalTCPProbe.refuses(host: "127.0.0.1", port: port, timeout: 2)
        XCTAssertTrue(whenClosed)
    }

    func testAndroidTakesPriorityOverADB() {
        let report = classify(
            openPorts: [6466, 5555],
            openKinds: [.androidTVRemote, .androidADB]
        )

        XCTAssertTrue(
            report.headline.contains("try connecting again"),
            "Android TV remote should outrank the bare ADB finding"
        )
    }

    func testServicePortMapIsUniqueAndCoversCanon() {
        let ports = TVNetworkDiagnostics.servicePorts.map(\.port)
        XCTAssertEqual(ports.count, Set(ports).count, "Ports must be unique")

        for canonical: UInt16 in [6466, 6467, 8001, 8002, 3000, 3001, 8060, 8080, 1925, 1926, 5555] {
            XCTAssertTrue(
                ports.contains(canonical),
                "Port map should include \(canonical)"
            )
        }
    }
}

private actor ProbeConcurrencyRecorder {
    private var active = 0
    private var peak = 0
    private var seen: [UInt16] = []

    func begin(_ port: UInt16) {
        active += 1
        peak = max(peak, active)
        seen.append(port)
    }

    func end() { active -= 1 }

    func report() -> (Int, [UInt16]) { (peak, seen) }
}

extension TVNetworkDiagnosticsTests {
    func testBoundedProbeBatchDeduplicatesPortsAndKeepsOnlyAnswers() async {
        let recorder = ProbeConcurrencyRecorder()
        let ports: [UInt16] = [1, 2, 3, 4, 5, 6, 7, 8, 1, 2]
        let open = await TVNetworkDiagnostics.probePorts(
            host: "192.168.1.24",
            ports: ports
        ) { _, port in
            await recorder.begin(port)
            try? await Task.sleep(nanoseconds: 10_000_000)
            await recorder.end()
            return port.isMultiple(of: 2)
        }
        let (peak, seen) = await recorder.report()
        XCTAssertEqual(open, Set<UInt16>([2, 4, 6, 8]))
        XCTAssertEqual(seen.sorted(), Array(1...8).map { UInt16($0) })
        XCTAssertLessThanOrEqual(peak, 4)
    }

    func testEmptyProbeBatchDoesNotCallTransport() async {
        let open = await TVNetworkDiagnostics.probePorts(host: "192.168.1.24", ports: []) { _, _ in
            XCTFail("Empty batches must not open sockets")
            return true
        }
        XCTAssertTrue(open.isEmpty)
    }
}

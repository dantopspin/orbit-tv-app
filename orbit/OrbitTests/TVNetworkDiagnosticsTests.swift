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
        let port = try await listener.startAndWait()

        let whileOpen = await LocalTCPProbe.answer(host: "127.0.0.1", port: port, timeout: 2)
        XCTAssertEqual(whileOpen, .open)

        listener.cancel()
        try await Task.sleep(nanoseconds: 200_000_000)
        let whenClosed = await LocalTCPProbe.answer(host: "127.0.0.1", port: port, timeout: 2)
        XCTAssertEqual(whenClosed, .refused)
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
        let answers = await TVNetworkDiagnostics.probePorts(
            host: "192.168.1.24",
            ports: ports
        ) { _, port in
            await recorder.begin(port)
            try? await Task.sleep(nanoseconds: 10_000_000)
            await recorder.end()
            return port.isMultiple(of: 2) ? .open : .silent
        }
        let (peak, seen) = await recorder.report()
        XCTAssertEqual(Set(answers.filter { $0.value == .open }.keys), Set<UInt16>([2, 4, 6, 8]))
        XCTAssertEqual(seen.sorted(), Array(1...8).map { UInt16($0) })
        XCTAssertLessThanOrEqual(peak, 4)
    }

    func testEmptyProbeBatchDoesNotCallTransport() async {
        let answers = await TVNetworkDiagnostics.probePorts(host: "192.168.1.24", ports: []) { _, _ in
            XCTFail("Empty batches must not open sockets")
            return .open
        }
        XCTAssertTrue(answers.isEmpty)
    }
}

// A copy of what was measured on a real X96Q PRO box on 28 December 2026:
// it answers pings, sometimes only after seconds, refuses every port Orbit
// knows, and announces no Android TV service. Its settings list Android TV
// Remote Service as installed and enabled. The answers here are SIMULATED.

private actor PretendX96Q {
    /// How long the box takes to say "closed". A look that gives up sooner
    /// sees nothing, like the real thing.
    let delay: TimeInterval
    private(set) var looks: [UInt16: Int] = [:]

    init(delay: TimeInterval = 0.03) { self.delay = delay }

    func look(_ port: UInt16, _ timeout: TimeInterval) -> TVAddressAnswer {
        looks[port, default: 0] += 1
        return delay <= timeout ? .refused : .silent
    }
}

extension TVNetworkDiagnosticsTests {
    private func check(_ box: PretendX96Q) async -> TVDiagnosticsReport {
        await TVNetworkDiagnostics.probe(
            host: "192.168.1.24", look: { _, port, timeout in await box.look(port, timeout) }, legacyServices: { 0 }
        )
    }

    func testABoxWithAStoppedRemoteServiceIsExplained() async {
        let box = PretendX96Q()
        let report = await check(box)

        XCTAssertTrue(report.openFindings.isEmpty)
        XCTAssertEqual(report.closedPorts, Set(TVNetworkDiagnostics.servicePorts.map(\.port)))
        XCTAssertTrue(report.headline.hasPrefix("A device is on at this address"), report.headline)
        // Nothing it did shows a brand or a pairing problem.
        for wrong in ["Samsung", "LG", "Roku", "Fire TV", "pairing", "code"] {
            XCTAssertFalse(report.headline.contains(wrong), report.headline)
        }
        // The quick looks once each, and the patient one. Nothing is retried.
        let looks = await box.looks
        XCTAssertEqual(looks[6467], 1)
        XCTAssertLessThanOrEqual(looks.values.reduce(0, +), TVNetworkDiagnostics.servicePorts.count + 1)
    }

    func testABoxThatNeedsSecondsToAnswerIsNotCalledOff() async {
        // The average of the first ping test. The quick looks all miss it.
        let report = await check(PretendX96Q(delay: 3.438))

        XCTAssertEqual(report.closedPorts, [6466])
        XCTAssertTrue(report.headline.hasPrefix("A device is on at this address"), report.headline)
    }

    func testAnAddressThatNeverAnswersIsNotCalledClosed() async {
        let report = await check(PretendX96Q(delay: 60))

        XCTAssertTrue(report.closedPorts.isEmpty)
        XCTAssertTrue(report.headline.contains("No TV services answered"), report.headline)
    }

    func testAClosedPortIsNotDescribedAsSilence() {
        for kind in TVServiceKind.allCases {
            let closed = TVNetworkDiagnostics.note(for: kind, answered: false, closed: true, remoteServiceAnswered: false)
            XCTAssertTrue(closed.hasPrefix("Closed"), closed)
            let silent = TVNetworkDiagnostics.note(for: kind, answered: false, remoteServiceAnswered: false)
            XCTAssertFalse(silent.contains("Closed"), silent)
        }
    }

    @MainActor
    func testTypingTheAddressOfSuchABoxAddsNoTVAndEnds() async {
        let box = PretendX96Q()
        var sources = DiscoverySources.offline
        sources.diagnose = { host in
            await TVNetworkDiagnostics.probe(
                host: host, look: { _, port, timeout in await box.look(port, timeout) }, legacyServices: { 0 }
            )
        }
        let discovery = DiscoveryService(sources: sources)

        let device = await discovery.addManualTV(host: "192.168.1.24")

        XCTAssertNil(device, "Without a TV there is nothing to pair with")
        XCTAssertTrue(discovery.devices.isEmpty)
        XCTAssertFalse(discovery.isSearching)
        XCTAssertFalse(discovery.localNetworkDenied)
        XCTAssertEqual(discovery.lastError, discovery.lastDiagnostics?.headline)
        XCTAssertEqual(discovery.lastDiagnostics?.closedPorts.contains(6466), true)
    }
}

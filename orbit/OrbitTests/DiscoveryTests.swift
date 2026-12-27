import Darwin
import XCTest
@testable import Orbit

private func tv(
    _ id: String, _ host: String, _ platform: TVPlatform = .samsung, name: String = "TV"
) -> TVDevice {
    TVDevice(id: id, name: name, platform: platform, host: host)
}

private func reply(
    host: String, usn: String = "uuid:tv", target: String? = nil, server: String? = nil
) -> SSDPResponse {
    SSDPResponse(
        location: URL(string: "http://\(host):9197/dmr")!,
        usn: usn, searchTarget: target, server: server
    )
}

final class DiscoveredTVListTests: XCTestCase {
    func testLaterTVsJoinTheEndSoRowsNeverMove() {
        var list = DiscoveredTVList()
        list.addService(tv("samsung-1", "10.0.0.1", name: "Zebra"))
        list.addService(tv("lg-2", "10.0.0.2", .lgWebOS, name: "Apple"))

        XCTAssertEqual(list.devices.map(\.name), ["Zebra", "Apple"])
    }

    func testAConfirmedTVReplacesItsRoughRowInPlace() {
        var list = DiscoveredTVList()
        list.addBroadcast(tv("samsung-uuid:rough", "10.0.0.1"), response: reply(host: "10.0.0.1"))
        list.addService(tv("lg-2", "10.0.0.2", .lgWebOS))
        list.addService(tv("samsung-real", "10.0.0.1", name: "Living Room"))

        XCTAssertEqual(list.devices.map(\.id), ["samsung-real", "lg-2"])
        XCTAssertFalse(list.devices[0].discoveryAliases.contains("samsung-uuid:rough"),
                       "Sharing an address doesn't prove it is the same TV")
    }

    func testWeakerResultsNeverReplaceAConfirmedTV() {
        var list = DiscoveredTVList()
        list.addService(tv("samsung-real", "10.0.0.1"))
        list.addBroadcast(tv("samsung-uuid:rough", "10.0.0.1"), response: reply(host: "10.0.0.1"))
        list.addSaved(tv("saved-samsung-10.0.0.1", "10.0.0.1"))

        XCTAssertEqual(list.devices.map(\.id), ["samsung-real"])
    }

    func testOneTVOnTwoAddressesIsListedOnce() {
        var list = DiscoveredTVList()
        list.addService(tv("samsung-real", "10.0.0.1"))
        list.addService(tv("samsung-real", "10.0.0.9"))

        XCTAssertEqual(list.devices.map(\.host), ["10.0.0.1"])
    }

    func testBestBroadcastReplyNamesTheTVInAnyOrder() {
        let best = (tv("samsung-uuid:b", "10.0.0.1"), reply(host: "10.0.0.1", usn: "uuid:b", target: "urn:samsung.com:device:RemoteControlReceiver:1"))
        let other = (tv("samsung-uuid:a", "10.0.0.1"), reply(host: "10.0.0.1", usn: "uuid:a", target: "upnp:rootdevice"))

        for replies in [[best, other], [other, best]] {
            var list = DiscoveredTVList()
            for (device, response) in replies { list.addBroadcast(device, response: response) }
            XCTAssertEqual(list.devices.map(\.id), ["samsung-uuid:b"])
            XCTAssertEqual(list.devices.first?.discoveryAliases, ["samsung-uuid:a"])
        }
    }

    func testForgettingRemovesOnlyTheSavedRow() {
        var list = DiscoveredTVList()
        list.addSaved(tv("saved-samsung-10.0.0.1", "10.0.0.1"))
        list.addService(tv("lg-2", "10.0.0.2", .lgWebOS))
        list.removeSaved()

        XCTAssertEqual(list.devices.map(\.id), ["lg-2"])
    }
}

@MainActor
final class DiscoveryServiceScanTests: XCTestCase {
    /// Stays open until the test ends it, like a search still listening.
    private final class OpenSearch: @unchecked Sendable {
        let stream: AsyncStream<TVDevice>
        let continuation: AsyncStream<TVDevice>.Continuation
        init() { (stream, continuation) = AsyncStream<TVDevice>.makeStream() }
    }

    private func service(
        _ searches: [OpenSearch],
        broadcasts: @escaping @Sendable (@escaping @Sendable (SSDPResponse) -> Void) async -> Bool = { _ in true }
    ) -> DiscoveryService {
        var sources = DiscoverySources.offline
        sources.broadcasts = broadcasts
        sources.services = searches.map { search in { search.stream } }
        sources.savedTV = { _ in nil }
        sources.isDenied = { false }
        return DiscoveryService(sources: sources)
    }

    private func wait(_ what: String, until condition: () -> Bool) async {
        for _ in 0..<400 where !condition() { try? await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertTrue(condition(), what)
    }

    func testATVIsShownWhileOtherSearchesStillRun() async {
        let fast = OpenSearch(), slow = OpenSearch()
        let discovery = service([fast, slow])
        discovery.startScan()
        fast.continuation.yield(tv("samsung-real", "10.0.0.1"))

        await wait("The TV is shown right away") { discovery.devices.count == 1 }
        XCTAssertTrue(discovery.isSearching)

        slow.continuation.yield(tv("lg-2", "10.0.0.2", .lgWebOS))
        await wait("The second TV joins it") { discovery.devices.count == 2 }

        fast.continuation.finish()
        slow.continuation.finish()
        await wait("The scan ends when every search has") { !discovery.isSearching }
        XCTAssertEqual(discovery.devices.map(\.id), ["samsung-real", "lg-2"])
        XCTAssertFalse(discovery.automaticSearchLimited)
    }

    func testAnAddressIsNotBlamedWhileLocalNetworkIsOff() async {
        var sources = DiscoverySources.offline
        sources.isReachable = { _, _, _ in false }
        sources.vestelAddress = { _ in nil }
        sources.panasonicAddress = { _ in nil }
        sources.isDenied = { true }
        let discovery = DiscoveryService(sources: sources)
        // Nothing listens here, so the brands without a stand-in fail at once.
        let device = await discovery.addManualTV(host: "192.168.77.77")

        XCTAssertNil(device)
        XCTAssertTrue(discovery.localNetworkDenied)
        XCTAssertEqual(discovery.lastError, TVConnectionProblem.localNetworkMessage)
        XCTAssertNil(discovery.lastDiagnostics)
    }

    func testStoppingKeepsTheListAndIgnoresLateTVs() async {
        let search = OpenSearch()
        let discovery = service([search])
        discovery.startScan()
        search.continuation.yield(tv("samsung-real", "10.0.0.1"))
        await wait("Shown") { discovery.devices.count == 1 }

        discovery.stopScan()
        search.continuation.yield(tv("lg-2", "10.0.0.2", .lgWebOS))
        try? await Task.sleep(nanoseconds: 50_000_000)

        XCTAssertEqual(discovery.devices.map(\.id), ["samsung-real"])
        XCTAssertFalse(discovery.isSearching)
    }

    func testATVSurvivesReplyThatDoesNotNameItsBrand() async {
        let discovery = service([], broadcasts: { report in
            report(reply(host: "10.0.0.1", target: "urn:samsung.com:device:RemoteControlReceiver:1"))
            report(reply(host: "10.0.0.1", target: "upnp:rootdevice", server: "Linux UPnP/1.0"))
            return true
        })
        discovery.startScan()

        await wait("Finished") { !discovery.isSearching }
        XCTAssertEqual(discovery.devices.map(\.platform), [.samsung])
    }

    func testABlockedSearchIsReportedOnlyWhenNothingWasFound() async {
        let blocked = service([], broadcasts: { _ in false })
        blocked.startScan()
        await wait("Finished") { !blocked.isSearching }
        XCTAssertTrue(blocked.automaticSearchLimited)
        // That alone is no proof that Local Network is off.
        XCTAssertFalse(blocked.localNetworkDenied)

        let search = OpenSearch()
        search.continuation.yield(tv("samsung-real", "10.0.0.1"))
        search.continuation.finish()
        let found = service([search], broadcasts: { _ in false })
        found.startScan()
        await wait("Finished") { !found.isSearching }
        XCTAssertFalse(found.automaticSearchLimited)
    }
}

@MainActor
final class ManualAddressTests: XCTestCase {
    private final class PortLog: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [(ports: [UInt16], timeout: TimeInterval)] = []
        func add(_ ports: [UInt16], _ timeout: TimeInterval) {
            lock.lock(); entries.append((ports, timeout)); lock.unlock()
        }
        var slowAndroidChecks: Int {
            lock.lock(); defer { lock.unlock() }
            return entries.filter { $0.ports.contains(6466) && $0.timeout > 2 }.count
        }
    }

    // A test-only address range, so nothing on a real network can answer.
    private let host = "169.254.0.1"

    private func service(_ log: PortLog, answers: @escaping @Sendable ([UInt16], TimeInterval) -> Bool,
                         identified: TVDevice?) -> DiscoveryService {
        var sources = DiscoverySources.offline
        sources.isReachable = { _, ports, timeout in
            log.add(ports, timeout)
            return answers(ports, timeout)
        }
        sources.identify = { candidate in candidate.platform == identified?.platform ? identified : nil }
        return DiscoveryService(sources: sources)
    }

    func testASamsungTVDoesNotWaitForTheSlowAndroidCheck() async {
        let log = PortLog()
        let found = await service(log, answers: { ports, _ in ports.contains(8002) },
                                  identified: tv("samsung-real", host)).addManualTV(host: host)

        XCTAssertEqual(found?.id, "samsung-real")
        XCTAssertEqual(log.slowAndroidChecks, 0)
    }

    func testAWakingAndroidBoxStillGetsItsSlowCheck() async {
        let log = PortLog()
        let found = await service(log, answers: { ports, timeout in ports.contains(6466) && timeout > 2 },
                                  identified: nil).addManualTV(host: host)

        XCTAssertEqual(found?.platform, .androidTV)
        XCTAssertEqual(log.slowAndroidChecks, 1)
    }

    func testAnotherDeviceOnASamsungPortDoesNotHideAnAndroidBox() async {
        let log = PortLog()
        let found = await service(log, answers: { ports, timeout in
            ports.contains(8002) || (ports.contains(6466) && timeout > 2)
        }, identified: nil).addManualTV(host: host)

        XCTAssertEqual(found?.platform, .androidTV)
    }
}

final class TVDiscoveryStreamTests: XCTestCase {
    private actor Counter {
        private(set) var running = 0, peak = 0, calls = 0
        func enter() -> Int { running += 1; calls += 1; peak = max(peak, running); return calls }
        func leave() { running -= 1 }
    }

    private func numbers(_ count: Int) -> AsyncStream<Int> {
        AsyncStream { continuation in
            (0..<count).forEach { continuation.yield($0) }
            continuation.finish()
        }
    }

    func testChecksStayWithinTheLimitAndAllReport() async {
        let counter = Counter(), inputs = numbers(12)
        let results = TVDiscoveryStream.make { (report: @escaping @Sendable (Int) -> Void) in
            await TVDiscoveryStream.check(inputs, limit: 3, retryAfter: 0, using: { value in
                _ = await counter.enter()
                try? await Task.sleep(nanoseconds: 5_000_000)
                await counter.leave()
                return .found(value)
            }, report: report)
        }
        var seen: Set<Int> = []
        for await value in results { seen.insert(value) }

        let peak = await counter.peak
        XCTAssertEqual(seen, Set(0..<12))
        XCTAssertLessThanOrEqual(peak, 3)
    }

    func testOneFailureIsTriedAgainButASkipIsNot() async {
        let failing = Counter(), skipping = Counter()
        let one = numbers(1), other = numbers(1)
        let recovered = TVDiscoveryStream.make { (report: @escaping @Sendable (Int) -> Void) in
            await TVDiscoveryStream.check(one, retryAfter: 0.01, using: { value in
                await failing.enter() == 1 ? .failed : .found(value)
            }, report: report)
            await TVDiscoveryStream.check(other, retryAfter: 0.01, using: { _ in
                _ = await skipping.enter()
                return .skipped
            }, report: report)
        }
        var seen: [Int] = []
        for await value in recovered { seen.append(value) }

        let failingCalls = await failing.calls, skippingCalls = await skipping.calls
        XCTAssertEqual(seen, [0])
        XCTAssertEqual(failingCalls, 2)
        XCTAssertEqual(skippingCalls, 1)
    }

    func testTakingTheFirstResultCancelsTheRest() async {
        let cancelled = expectation(description: "The rest of the search stops")
        let first = await TVDiscoveryStream.first(where: { $0 > 1 }) { (report: @escaping @Sendable (Int) -> Void) in
            report(1)
            report(2)
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            if Task.isCancelled { cancelled.fulfill() }
        }

        XCTAssertEqual(first, 2)
        await fulfillment(of: [cancelled], timeout: 2)
    }

    func testARefusedPortAnswersWithoutUsingItsTimeout() async throws {
        // A port that was free a moment ago, so nothing is listening on it.
        let socketFD = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(socketFD, $0, length) == 0 && getsockname(socketFD, $0, &length) == 0
            }
        }
        Darwin.close(socketFD)
        try XCTSkipUnless(bound)

        let start = ProcessInfo.processInfo.systemUptime
        let reached = await LocalTCPProbe.isReachable(
            host: "127.0.0.1", port: UInt16(bigEndian: address.sin_port), timeout: 10
        )

        XCTAssertFalse(reached)
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - start, 5)
    }
}

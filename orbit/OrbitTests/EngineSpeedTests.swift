import Darwin
import XCTest
@testable import Orbit

/// Orbit's own part of the time, against pretend TVs that answer at once. It
/// says nothing about how fast a real TV or Wi-Fi is, nor about the battery.
/// Limits are far above what a MacBook Air M4 measured, so that a busy test
/// machine passes and a real slowdown doesn't. Each result is printed.
@MainActor
final class EngineSpeedTests: XCTestCase {
    private static let brands: [TVPlatform] = [.samsung, .lgWebOS, .vizio, .philips, .panasonic, .vestel]
    private let host = "192.168.82.10"
    private var saved: [(TVPlatform, String)] = []

    override func tearDown() async throws {
        for (platform, id) in saved { PairingCredentialStore.remove(platform: platform, deviceID: id) }
        PretendHome.shared.put(nil, at: host)
    }

    private func milliseconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
    }

    private static func memory() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }

    /// Processor time of the whole test app so far, in seconds.
    private static func work() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        func seconds(_ time: timeval) -> Double { Double(time.tv_sec) + Double(time.tv_usec) / 1e6 }
        return seconds(usage.ru_utime) + seconds(usage.ru_stime)
    }

    func testEveryBrandConnectsAndPressesWithoutDelay() async throws {
        let clock = ContinuousClock()
        for brand in Self.brands {
            let tv = PretendSet(brand, serial: "0a1b2c3d4e5f")
            PretendHome.shared.put(tv, at: host)
            var id: String?
            var first = 0.0, again: [Double] = [], press: [Double] = []
            for round in 0..<11 {
                let remote = PretendHome.adapter(brand, host: host, expecting: id)
                let time = milliseconds(try await clock.measure {
                    let info = try await remote.connect()
                    if case .pin = info.pairingRequirement { try await remote.pair(using: .pin("1234")) }
                })
                if round == 0 { first = time } else { again.append(time) }
                id = remote.device.id
                for _ in 0..<10 { press.append(milliseconds(try await clock.measure { try await remote.send(.up) })) }
                await remote.disconnect()
            }
            saved.append((brand, id!))
            let (usual, usualPress) = (again.sorted()[again.count / 2], press.sorted()[press.count / 2])
            print(String(format: "SPEED %@ first %.1f ms, again %.1f ms, press %.2f ms", "\(brand)", first, usual, usualPress))
            XCTAssertLessThan(usual, 400, "\(brand)")
            XCTAssertLessThan(usualPress, 200, "\(brand)")
        }
    }

    /// 40 rounds to warm up, then the memory may hardly grow any more.
    func testMemoryStaysLevelOverManyConnections() async throws {
        for brand in [TVPlatform.samsung, .lgWebOS] {
            PretendHome.shared.put(PretendSet(brand, serial: "0a1b2c3d4e5f"), at: host)
            var id: String?
            func round() async throws {
                let remote = PretendHome.adapter(brand, host: host, expecting: id)
                _ = try await remote.connect()
                id = remote.device.id
                try await remote.send(.up)
                await remote.disconnect()
            }
            for _ in 0..<40 { try await round() }
            let before = Self.memory()
            for _ in 0..<200 { try await round() }
            let growth = Self.memory() - before
            saved.append((brand, id!))
            print(String(format: "MEMORY %@ %.2f MB more after 200 connections", "\(brand)", growth))
            XCTAssertLessThan(growth, 12, "\(brand)")
        }
    }

    /// The TV is off for a long time, and Orbit tries again and again.
    func testManyFailedConnectionsLeaveNothingBehind() async throws {
        for brand in Self.brands {
            let tv = PretendSet(brand, serial: "0a1b2c3d4e5f")
            PretendHome.shared.put(tv, at: host)
            tv.fault = .refused
            var leftovers: [() -> AnyObject?] = [], before = 0.0
            for round in 0..<140 {
                if round == 40 { before = Self.memory() }
                let remote = PretendHome.adapter(brand, host: host)
                do {
                    _ = try await remote.connect()
                    XCTFail("\(brand) connected to nobody")
                } catch {}
                await remote.disconnect()
                leftovers.append { [weak remote] in remote }
            }
            let growth = Self.memory() - before
            for _ in 0..<200 where leftovers.contains(where: { $0() != nil }) { try await Task.sleep(nanoseconds: 5_000_000) }
            print(String(format: "MEMORY %@ %.2f MB more after 100 failures", "\(brand)", growth))
            XCTAssertEqual(leftovers.filter { $0() != nil }.count, 0, "\(brand)")
            XCTAssertLessThan(growth, 12, "\(brand)")
        }
        XCTAssertEqual(PretendChannel.openCount, 0)
    }

    /// From the announcement to the list, and until the search is over. The
    /// three seconds the real search listens aren't part of it.
    func testAnAnnouncedTVIsListedAtOnce() async throws {
        let clock = ContinuousClock()
        var firsts: [Double] = [], totals: [Double] = []
        for _ in 0..<20 {
            var sources = DiscoverySources.offline
            sources.services = [{
                AsyncStream { stream in
                    for number in 1...10 {
                        stream.yield(TVDevice(id: "samsung-\(number)", name: "TV", platform: .samsung, host: "192.168.82.\(number)"))
                    }
                    stream.finish()
                }
            }]
            let discovery = DiscoveryService(sources: sources), started = clock.now
            discovery.startScan()
            while discovery.devices.isEmpty { await Task.yield() }
            firsts.append(milliseconds(started.duration(to: .now)))
            while discovery.isSearching { await Task.yield() }
            totals.append(milliseconds(started.duration(to: .now)))
            XCTAssertEqual(discovery.devices.count, 10)
        }
        let (first, total) = (firsts.sorted()[10], totals.sorted()[10])
        print(String(format: "SPEED finding: first TV %.2f ms, all ten %.2f ms", first, total))
        XCTAssertLessThan(first, 200)
    }

    /// An open remote nobody touches has nothing to do.
    func testAnOpenRemoteRests() async throws {
        let keys = [AppSettings.Keys.savedDevices, AppSettings.Keys.selectedDeviceID, AppSettings.Keys.freeDeviceID,
                    AppSettings.Keys.lastConnectedAt, AppSettings.Keys.lastReachedTV, AppSettings.Keys.pairedHistoryIDs]
        keys.forEach(UserDefaults.standard.removeObject)
        defer { keys.forEach(UserDefaults.standard.removeObject) }
        PretendHome.shared.put(PretendSet(.lgWebOS, serial: "0a1b2c3d4e5f"), at: host)
        let model = AppModel.offline()
        model.makeAdapter = { PretendHome.adapter($0.platform, host: $0.host, expecting: $1) }
        model.deviceStore.addOrUpdate(TVDevice(id: "lg-\(host)", name: "TV", platform: .lgWebOS, host: host))
        model.connect()
        for _ in 0..<600 where model.connectionState != .connected { try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertEqual(model.connectionState, .connected)
        saved.append((.lgWebOS, "lg-0a1b2c3d4e5f"))
        try await Task.sleep(nanoseconds: 1_000_000_000)

        let before = Self.work()
        try await Task.sleep(nanoseconds: 3_000_000_000)
        let busy = (Self.work() - before) / 3 * 100
        print(String(format: "REST %.2f %% of one processor core", busy))
        XCTAssertLessThan(busy, 15)
        model.deviceStore.devices.forEach(model.forget)
    }
}

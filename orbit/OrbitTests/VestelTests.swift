import XCTest
@testable import Orbit

/// A pretend Vestel TV. Nothing here touches the network.
private final class FakeVestelTV: URLProtocol, @unchecked Sendable {
    enum Kind { case older, middle, newer }

    final class State: @unchecked Sendable {
        let kind: Kind
        private let lock = NSLock()
        private var log: [URLRequest] = []
        private var bodies: [String] = []
        private var working = 0
        private var busiest = 0
        var description: String
        var applicationURL: String?
        var pressStatus = 200
        var checkStatus: Int?
        var refusals = 0
        /// Happens while the TV refuses a press.
        var whenRefusing: (() -> Void)?
        var descriptionError: URLError.Code?
        var pressError: URLError.Code?
        /// What the TV says about each app it knows.
        var apps: [String: String] = [:]

        init(_ kind: Kind, host: String, description: String? = nil) {
            self.kind = kind
            self.description = description ?? VestelFixtures.newer()
            switch kind {
            case .older: applicationURL = "http://\(host):56792/apps/"
            case .middle, .newer: applicationURL = "http://\(host):56789/apps/"
            }
        }

        var requests: [URLRequest] { lock.withLock { log } }
        var presses: [String] { lock.withLock { bodies } }
        var peak: Int { lock.withLock { busiest } }
        /// Reading this address restarts one real TV.
        var restarted: Bool {
            requests.contains { $0.httpMethod != "POST" && $0.url!.path.hasPrefix("/apps/vr") }
        }

        fileprivate func begin(_ request: URLRequest, body: String) {
            lock.withLock {
                log.append(request)
                if request.httpMethod == "POST" { bodies.append(body) }
                working += 1
                busiest = max(busiest, working)
            }
        }

        fileprivate func end() { lock.withLock { working -= 1 } }

        fileprivate func answer(_ request: URLRequest) -> Result<(Int, String, [String: String]), URLError> {
            let path = request.url!.path, port = request.url!.port ?? 80
            if path == "/dd.xml", let descriptionError { return .failure(URLError(descriptionError)) }
            if path == "/dd.xml", port == (kind == .older ? 56_792 : 56_790) {
                return .success((200, description, applicationURL.map { ["Application-URL": $0] } ?? [:]))
            }
            if request.httpMethod == "POST" {
                if lock.withLock({ refusals > 0 ? { refusals -= 1; return true }() : false }) {
                    whenRefusing?()
                    return .failure(URLError(.cannotConnectToHost))
                }
                if let pressError { return .failure(URLError(pressError)) }
            }
            if port == 56_789, let app = apps[String(path.dropFirst("/apps/".count))] {
                return .success((request.httpMethod == "POST" ? 201 : 200, app, [:]))
            }
            switch (kind, port, path) {
            case (.older, 56_791, "/apps/vr/remote"), (.middle, 56_789, "/apps/vr/remote"):
                return .success((pressStatus, "", [:]))
            case (.newer, 56_789, "/apps/SmartCenter"):
                return .success((request.httpMethod == "POST" ? pressStatus : checkStatus ?? 200, "running", [:]))
            default:
                return .success((404, "", [:]))
            }
        }
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var tvs: [String: State] = [:]

    static func plugIn(_ state: State, host: String) -> VestelHTTP {
        lock.withLock { tvs[host] = state }
        return VestelHTTP {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [FakeVestelTV.self]
            return configuration
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let host = request.url?.host, let tv = Self.lock.withLock({ Self.tvs[host] }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        tv.begin(request, body: Self.body(of: request))
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.02) { [self] in
            let answer = tv.answer(request)
            tv.end()
            switch answer {
            case .failure(let error): client?.urlProtocol(self, didFailWithError: error)
            case .success(let (status, body, headers)):
                let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: Data(body.utf8))
                client?.urlProtocolDidFinishLoading(self)
            }
        }
    }

    private static func body(of request: URLRequest) -> String {
        if let data = request.httpBody { return String(decoding: data, as: UTF8.self) }
        guard let stream = request.httpBodyStream else { return "" }
        stream.open()
        defer { stream.close() }
        var buffer = [UInt8](repeating: 0, count: 1024)
        let count = stream.read(&buffer, maxLength: buffer.count)
        return String(decoding: buffer.prefix(max(0, count)), as: UTF8.self)
    }
}

private enum VestelFixtures {
    static func newer(
        friendlyName: String = "DAEWOO_48:6d:bb:01:02:03", manufacturer: String = "Vestel",
        udn: String = "uuid:one", extra: String = "<mac>48:6D:BB:01:02:03</mac><wifi_mac>48:6d:bb:0a:0b:0c</wifi_mac>"
    ) -> String {
        var xml = "<?xml version=\"1.0\"?><root xmlns=\"urn:schemas-upnp-org:device-1-0\"><device>"
        xml += "<deviceType>urn:schemas-upnp-org:device:tvdevice:1</deviceType>"
        xml += "<friendlyName>\(friendlyName)</friendlyName><manufacturer>\(manufacturer)</manufacturer>"
        xml += "<modelName>TV</modelName><UDN>\(udn)</UDN>"
        xml += "<locale>\(extra)</locale></device></root>"
        return xml
    }

    /// The older kind never says "Vestel", only its own extra fields.
    static let older: String = newer(
        friendlyName: "HITACHI_50:8a:0f:01:02:03", manufacturer: "HITACHI",
        extra: "<name>HITACHI</name><tv_version>MB110</tv_version><software_version>1</software_version><mac>50:8a:0f:01:02:03</mac>"
    )

    static func tv(_ xml: String, host: String = "192.168.1.50", services: String? = nil) -> VestelTV? {
        VestelTV(host: host, port: 56_790, reply: .init(status: 200, body: Data(xml.utf8), applicationURL: services))
    }
}

final class VestelDescriptionTests: XCTestCase {
    func testBothKindsAreRecognisedAndNamed() {
        XCTAssertEqual(VestelFixtures.tv(VestelFixtures.newer())?.name, "DAEWOO TV")
        XCTAssertEqual(VestelFixtures.tv(VestelFixtures.older)?.name, "HITACHI TV")
        XCTAssertEqual(VestelFixtures.tv(VestelFixtures.newer(friendlyName: "Kitchen TV"))?.name, "Kitchen TV")
    }

    /// A Haier made by Vestel: no maker named, and two different hardware addresses.
    func testATVThatLeavesOutItsMakerIsStillRecognised() {
        let xml = VestelFixtures.newer(
            friendlyName: "HAIER_70:54:b4:01:02:03", manufacturer: " ",
            extra: "<tv_version>MB130_VESTEL</tv_version><mac>70:54:B4:0A:0B:0C</mac>")
        let tv = VestelFixtures.tv(xml)
        XCTAssertEqual(tv?.name, "HAIER TV")
        XCTAssertEqual(tv?.id, "vestel-7054b40a0b0c")
    }

    func testOtherDevicesAreNotVestel() {
        let chromecast = VestelFixtures.newer(friendlyName: "Bedroom", manufacturer: "Google Inc.", extra: "")
        XCTAssertNil(VestelFixtures.tv(chromecast))
        let other = VestelFixtures.newer(manufacturer: "Other", extra: "<mac>48:6D:BB:01:02:03</mac>")
        XCTAssertNil(VestelFixtures.tv(other))
        let hisense = VestelFixtures.newer(friendlyName: "Smart TV", manufacturer: "Hisense",
                                           extra: "<tv_version>1</tv_version><mac>48:6D:BB:01:02:03</mac>")
        XCTAssertNil(VestelFixtures.tv(hisense), "Hisense publishes a similar page")
        XCTAssertNil(VestelFixtures.tv("<!DOCTYPE root>" + VestelFixtures.newer()))
        XCTAssertNil(VestelFixtures.tv("<root><manufacturer>Vestel"))
        XCTAssertNil(VestelFixtures.tv(""))
    }

    func testTheHardwareAddressIsTheIdentityNotTheChangingID() throws {
        let first = try XCTUnwrap(VestelFixtures.tv(VestelFixtures.newer(udn: "uuid:one")))
        let restarted = try XCTUnwrap(VestelFixtures.tv(VestelFixtures.newer(udn: "uuid:two"), host: "192.168.1.99"))
        XCTAssertEqual(first.id, "vestel-486dbb010203")
        XCTAssertEqual(first.id, restarted.id)
        XCTAssertEqual(TVReconnectIdentity.expectedID(for: first.device), first.id)
        XCTAssertEqual(first.device.discoveryIDs, ["vestel-486dbb0a0b0c"])
        XCTAssertNil(first.device.macAddresses, "Orbit must not offer to wake it")
    }

    func testWithoutAHardwareAddressTheTVIsNeverTreatedAsProven() throws {
        for extra in ["", "<mac>00:00:00:00:00:00</mac>", "<mac>unknown</mac>", "<mac>ff:ff:ff:ff:ff:ff</mac>"] {
            let tv = try XCTUnwrap(VestelFixtures.tv(VestelFixtures.newer(friendlyName: "Daewoo", extra: extra)))
            XCTAssertEqual(tv.id, "vestel-192.168.1.50")
            XCTAssertNil(TVReconnectIdentity.expectedID(for: tv.device))
        }
    }

    func testTheServicesAddressMustPointBackAtTheTV() {
        let good = "http://192.168.1.50:50000/apps/"
        XCTAssertEqual(VestelFixtures.tv(VestelFixtures.newer(), services: good)?.servicesURL?.port, 50_000)
        for bad in ["http://192.168.1.51:56789/apps/", "http://example.com:56789/apps/", "http://192.168.1.50:1986/apps/",
                    "https://192.168.1.50:56789/apps/", "http://192.168.1.50/apps/", "nonsense"] {
            XCTAssertNil(VestelFixtures.tv(VestelFixtures.newer(), services: bad)?.servicesURL, bad)
        }
    }

    func testDangerousAddressesAreNeverContacted() throws {
        func allowed(_ text: String, _ method: String) throws -> Bool {
            VestelSafety.allows(try XCTUnwrap(URL(string: text)), method: method)
        }
        for method in ["GET", "POST"] {
            XCTAssertFalse(try allowed("http://192.168.1.50:1986/", method))
            XCTAssertFalse(try allowed("http://8.8.8.8:56789/dd.xml", method))
        }
        for path in ["apps/vr", "apps/vr/", "apps/vr/remote", "APPS/VR/remote", "apps//vr/remote", "apps/%76r/remote"] {
            XCTAssertFalse(try allowed("http://192.168.1.50:56791/\(path)", "GET"), path)
            XCTAssertFalse(try allowed("http://192.168.1.50:56791/\(path)", "HEAD"), path)
        }
        XCTAssertTrue(try allowed("http://192.168.1.50:56791/apps/vr/remote", "POST"))
        XCTAssertTrue(try allowed("http://192.168.1.50:56790/dd.xml", "GET"))
    }

    func testOnlyLikelyRepliesAreRead() throws {
        func reply(_ location: String, target: String = "", server: String = "") throws -> SSDPResponse {
            SSDPResponse(location: try XCTUnwrap(URL(string: location)), usn: nil, searchTarget: target, server: server)
        }
        let dial = "urn:dial-multiscreen-org:service:dial:1"
        XCTAssertTrue(VestelTVReader.isWorthReading(try reply("http://192.168.1.50:56790/dd.xml")))
        XCTAssertTrue(VestelTVReader.isWorthReading(try reply("http://192.168.1.50:9080", target: dial)))
        XCTAssertFalse(VestelTVReader.isWorthReading(try reply("http://192.168.1.1:5000/router.xml")))
        XCTAssertFalse(VestelTVReader.isWorthReading(try reply("http://8.8.8.8:56790/dd.xml", target: dial)))
        XCTAssertFalse(VestelTVReader.isWorthReading(try reply("http://192.168.1.50:8001/dd.xml", server: "Samsung")))
    }

    func testAnOlderTVIsFoundEvenWhenItsReplyPointsElsewhere() async throws {
        let host = "192.168.1.60"
        let state = FakeVestelTV.State(.older, host: host, description: VestelFixtures.older)
        let http = FakeVestelTV.plugIn(state, host: host)
        let tv = await VestelTVReader.read(host: host, http: http, isReachable: { _, _ in true })
        XCTAssertEqual(tv?.port, 56_792)
        XCTAssertEqual(tv?.id, "vestel-508a0f010203")
        XCTAssertFalse(state.restarted)
    }
}

@MainActor
final class VestelDiscoveryTests: XCTestCase {
    func testAFoundTVIsListedOnceAndTheScanWaitsForIt() async throws {
        let tv = try XCTUnwrap(VestelFixtures.tv(VestelFixtures.newer()))
        var sources = DiscoverySources.offline
        sources.services = []
        sources.savedTV = { _ in nil }
        sources.broadcasts = { report in
            for port in [9080, 56_790] {
                report(SSDPResponse(location: URL(string: "http://192.168.1.50:\(port)/dd.xml")!, usn: nil,
                                    searchTarget: "urn:dial-multiscreen-org:service:dial:1", server: nil))
            }
            try? await Task.sleep(nanoseconds: 20_000_000)
            return true
        }
        sources.vestelReply = { _ in
            try? await Task.sleep(nanoseconds: 200_000_000)
            return tv
        }
        let discovery = DiscoveryService(sources: sources)
        discovery.startScan()
        for _ in 0..<400 where discovery.isSearching { try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertFalse(discovery.isSearching)
        XCTAssertEqual(discovery.devices.map(\.id), [tv.id])
    }

    func testAnEnteredAddressFindsIt() async throws {
        let tv = try XCTUnwrap(VestelFixtures.tv(VestelFixtures.newer()))
        var sources = DiscoverySources.offline
        sources.isReachable = { _, _, _ in false }
        sources.vestelAddress = { _ in tv }
        let found = await DiscoveryService(sources: sources).addManualTV(host: "192.168.1.50")
        XCTAssertEqual(found?.id, tv.id)
    }
}

#if DEBUG
@MainActor
final class VestelButtonTests: XCTestCase {
    private func adapter(_ state: FakeVestelTV.State, _ host: String, id: String? = nil, open: Bool = true) -> VestelTVAdapter {
        VestelTVAdapter(
            device: TVDevice(id: id ?? "vestel-\(host)", name: "TV", platform: .vestel, host: host),
            http: FakeVestelTV.plugIn(state, host: host),
            isReachable: { _, port in open || port != 56_791 }
        )
    }

    private func message(_ work: () async throws -> Void) async -> String? {
        do { try await work(); return nil } catch { return error.localizedDescription }
    }

    func testEveryKindOfTVGetsItsOwnButtonAddress() async throws {
        let cases: [(FakeVestelTV.Kind, String, String)] = [
            (.older, "192.168.1.61", "http://192.168.1.61:56791/apps/vr/remote"),
            (.middle, "192.168.1.62", "http://192.168.1.62:56789/apps/vr/remote"),
            (.newer, "192.168.1.63", "http://192.168.1.63:56789/apps/SmartCenter")
        ]
        for (kind, host, url) in cases {
            let state = FakeVestelTV.State(kind, host: host)
            let remote = adapter(state, host)
            _ = try await remote.connect()
            XCTAssertEqual(state.presses, [], "Connecting must not press anything")
            try await remote.send(.volumeUp)
            XCTAssertEqual(state.requests.last?.url?.absoluteString, url)
            XCTAssertEqual(state.presses, ["<?xml version='1.0' ?><remote><key code='1016'/></remote>"])
            XCTAssertFalse(state.restarted)
        }
    }

    func testVirtualRemoteIsExplainedWhenItIsOff() async throws {
        let refusing = FakeVestelTV.State(.newer, host: "192.168.1.64")
        refusing.checkStatus = 403
        let first = adapter(refusing, "192.168.1.64")
        let onConnect = await message { _ = try await first.connect() }
        XCTAssertEqual(onConnect, VestelTVAdapter.virtualRemoteHelp)

        let closed = adapter(.init(.older, host: "192.168.1.65"), "192.168.1.65", open: false)
        let older = await message { _ = try await closed.connect() }
        XCTAssertEqual(older, VestelTVAdapter.virtualRemoteHelp)

        let later = FakeVestelTV.State(.newer, host: "192.168.1.66")
        let remote = adapter(later, "192.168.1.66")
        _ = try await remote.connect()
        later.pressStatus = 403
        let onPress = await message { try await remote.send(.mute) }
        XCTAssertEqual(onPress, VestelTVAdapter.virtualRemoteHelp)
    }

    func testPressesGoOneAtATimeAndInOrder() async throws {
        let state = FakeVestelTV.State(.newer, host: "192.168.1.67")
        let remote = adapter(state, "192.168.1.67")
        _ = try await remote.connect()
        let commands: [RemoteCommand] = [.up, .down, .left, .right, .select, .back, .volumeDown, .mute, .home]
        var running: [Task<Void, Error>] = []
        for command in commands {
            running.append(Task { try await remote.send(command) })
            await Task.yield()
        }
        for task in running { try await task.value }
        let codes = state.presses.map { $0.filter(\.isNumber).dropFirst(2) }
        XCTAssertEqual(codes, ["1020", "1019", "1021", "1022", "1053", "1010", "1017", "1013", "1046"])
        XCTAssertEqual(state.peak, 1)
    }

    func testAPressIsRepeatedOnlyWhenItNeverArrived() async throws {
        let state = FakeVestelTV.State(.newer, host: "192.168.1.68")
        let remote = adapter(state, "192.168.1.68")
        _ = try await remote.connect()
        state.refusals = 1
        try await remote.send(.volumeUp)
        XCTAssertEqual(state.presses.count, 2, "One refused, one delivered")
        XCTAssertEqual(state.requests.suffix(3).map { $0.url!.path }, ["/apps/SmartCenter", "/dd.xml", "/apps/SmartCenter"],
                       "The description is read again before the second try")

        state.pressError = .timedOut
        let failure = await message { try await remote.send(.volumeUp) }
        XCTAssertNotNil(failure)
        XCTAssertEqual(state.presses.count, 3, "A press that may have arrived isn't sent again")
    }

    func testAPressIsNotRepeatedOnAnotherTV() async throws {
        let state = FakeVestelTV.State(.newer, host: "192.168.1.71")
        let remote = adapter(state, "192.168.1.71")
        _ = try await remote.connect()
        state.whenRefusing = { state.description = VestelFixtures.older }
        state.refusals = 1
        let failure = await message { try await remote.send(.volumeUp) }
        XCTAssertEqual(failure, TVConnectionProblem.otherDeviceMessage)
        XCTAssertEqual(state.presses.count, 1)
    }

    /// Not knowing who is there is a reason to stop, not to go on.
    func testAPressIsNotRepeatedWhenTheTVCannotBeRecognised() async throws {
        let troubles: [(FakeVestelTV.State) -> Void] = [
            { $0.description = "<html>hello</html>" }, { $0.descriptionError = .timedOut },
            { $0.descriptionError = .cannotConnectToHost }, { $0.descriptionError = .networkConnectionLost }
        ]
        for (index, trouble) in troubles.enumerated() {
            let host = "192.168.1.\(120 + index)", state = FakeVestelTV.State(.newer, host: host)
            let remote = adapter(state, host)
            _ = try await remote.connect()
            state.whenRefusing = { trouble(state) }
            state.refusals = 1
            let failure = await message { try await remote.send(.volumeUp) }
            XCTAssertNotNil(failure, "\(index)")
            XCTAssertNotEqual(failure, TVConnectionProblem.otherDeviceMessage, "\(index)")
            XCTAssertEqual(state.presses.count, 1, "\(index)")
        }
    }

    /// The restart gives a TV without a hardware address a new passing ID, so
    /// Orbit can't tell it from another one and stops.
    func testATVWithoutAnAddressOfItsOwnIsOnlyTrustedWhileItsPassingIDStays() async throws {
        let state = FakeVestelTV.State(.newer, host: "192.168.1.125", description: VestelFixtures.newer(friendlyName: "DAEWOO", extra: ""))
        let remote = adapter(state, "192.168.1.125")
        _ = try await remote.connect()
        try await remote.send(.up)
        state.description = VestelFixtures.newer(friendlyName: "DAEWOO", udn: "uuid:two", extra: "")
        let failure = await message { try await remote.send(.up) }
        XCTAssertEqual(failure, TVConnectionProblem.otherDeviceMessage)
        XCTAssertEqual(state.presses.count, 1)
    }

    func testATVWithoutButtonsStopsSayingConnected() async throws {
        for (status, help) in [(404, VestelTVAdapter.noButtonsHelp), (403, VestelTVAdapter.virtualRemoteHelp)] {
            let state = FakeVestelTV.State(.middle, host: "192.168.1.72")
            state.pressStatus = status
            let remote = adapter(state, "192.168.1.72")
            _ = try await remote.connect()
            var events = remote.events.makeAsyncIterator()
            let failure = await message { try await remote.send(.up) }
            XCTAssertEqual(failure, help)
            let event = await events.next()
            XCTAssertEqual(event, .pairingRevoked(message: help))
            _ = await message { try await remote.send(.up) }
            XCTAssertEqual(state.presses.count, 1, "Later presses wait until the user tries again")
        }
    }

    func testADifferentTVAtTheSavedAddressIsRefused() async {
        let state = FakeVestelTV.State(.newer, host: "192.168.1.69")
        let remote = adapter(state, "192.168.1.69", id: "vestel-486dbbffffff")
        let failure = await message { _ = try await remote.connect() }
        XCTAssertNotNil(failure)
        let press = await message { try await remote.send(.up) }
        XCTAssertNotNil(press)
        XCTAssertEqual(state.presses, [])
    }

    func testOnlyInstalledAppsAreOfferedAndOpened() async throws {
        let state = FakeVestelTV.State(.newer, host: "192.168.1.73")
        state.apps = ["Netflix": "<state>stopped</state>", "YouTube": "<state>installable=http://store</state>"]
        let remote = adapter(state, "192.168.1.73")
        let info = try await remote.connect()
        XCTAssertTrue(info.capabilities.contains(.appLaunching))
        let apps = try await remote.apps()
        XCTAssertEqual(apps.map(\.name), ["Netflix"])
        XCTAssertEqual(state.presses, [], "Looking must not open anything")

        try await remote.launch(app: apps[0])
        XCTAssertEqual(state.requests.last?.url?.path, "/apps/Netflix")
        XCTAssertEqual(state.requests.last?.httpMethod, "POST")
        for id in ["vr", "vr/remote", "../x", "SmartCenter"] {
            let failure = await message { try await remote.launch(app: TVApp(id: id, name: id)) }
            XCTAssertNotNil(failure, id)
        }
        XCTAssertFalse(state.restarted)
        XCTAssertEqual(state.peak, 1)
    }

    func testChannelsPlaybackAndSourceUseTheAgreedKeys() async throws {
        let state = FakeVestelTV.State(.newer, host: "192.168.1.74")
        let remote = adapter(state, "192.168.1.74")
        _ = try await remote.connect()
        for command: RemoteCommand in [.channelUp, .channelDown, .play, .pause, .rewind, .fastForward] {
            try await remote.send(command)
        }
        let inputs = try await remote.inputs()
        try await remote.select(input: inputs[0])
        let codes = state.presses.map { $0.filter(\.isNumber).dropFirst(2) }
        XCTAssertEqual(codes, ["1032", "1033", "1025", "1049", "1027", "1028", "1056"])
    }

    func testLeftOutButtonsNeverReachTheTV() async throws {
        let state = FakeVestelTV.State(.newer, host: "192.168.1.70")
        let remote = adapter(state, "192.168.1.70")
        let info = try await remote.connect()
        XCTAssertFalse(info.capabilities.contains(.power))
        for command: RemoteCommand in [.power, .menu, .digit1] {
            let failure = await message { try await remote.send(command) }
            XCTAssertNotNil(failure)
        }
        let typing = await message { try await remote.send(text: "hello") }
        XCTAssertNotNil(typing)
        XCTAssertEqual(state.presses, [])
        XCTAssertTrue(state.requests.allSatisfy { $0.url?.port != 1986 })
    }
}
#endif

import Foundation

// Beta: nobody has tried this on enough real TVs yet.

/// The three places Vestel TVs are known to take button presses.
enum VestelButtonAddress: Equatable {
    /// Older sets: always port 56791, whatever the description says.
    case older
    /// Sets in between: the older address on the port the TV names.
    case middle(port: Int)
    /// Newer sets.
    case newer(port: Int)

    func url(host: String) -> URL? {
        switch self {
        case .older: return URL(string: "http://\(host):56791/apps/vr/remote")
        case .middle(let port): return URL(string: "http://\(host):\(port)/apps/vr/remote")
        case .newer(let port): return URL(string: "http://\(host):\(port)/apps/SmartCenter")
        }
    }
}

enum VestelWire {
    static func keyCode(_ command: RemoteCommand) throws -> Int {
        switch command {
        case .up: return 1020
        case .down: return 1019
        case .left: return 1021
        case .right: return 1022
        case .select: return 1053
        case .back: return 1010
        case .volumeUp: return 1016
        case .volumeDown: return 1017
        case .mute: return 1013
        // Opens the app page on one set. Not confirmed on others.
        case .home: return 1046
        // Three independent projects agree on these.
        case .channelUp: return 1032
        case .channelDown: return 1033
        case .play: return 1025
        case .pause: return 1049
        case .rewind: return 1027
        case .fastForward: return 1028
        // Power only switches between on and standby, and standby takes the
        // TV off the network, so it could never be switched back on.
        case .power: throw TVControlError.unsupported
        case .menu, .guide, .info,
             .digit0, .digit1, .digit2, .digit3, .digit4,
             .digit5, .digit6, .digit7, .digit8, .digit9:
            throw TVControlError.unsupported
        }
    }

    static let source = 1056

    static func press(_ code: Int, at address: VestelButtonAddress, host: String) throws -> URLRequest {
        guard let url = address.url(host: host) else { throw TVControlError.invalidResponse }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        // Without the outer <remote> the TV answers OK and does nothing.
        request.httpBody = Data("<?xml version='1.0' ?><remote><key code='\(code)'/></remote>".utf8)
        if case .newer = address {
            request.setValue("text/plain; charset=ISO-8859-1", forHTTPHeaderField: "Content-Type")
            request.setValue("tv smart centre", forHTTPHeaderField: "application_name")
        } else {
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        }
        return request
    }
}

/// Opens apps through DIAL, the open standard phones use to start an app on a
/// TV. Names from Seagey/couch-tv (MIT), which opened Netflix and Prime Video
/// on a real Vestel set.
enum VestelApps {
    private static let known: [(app: TVApp, name: String)] = [
        (TVApp(id: "netflix", name: "Netflix"), "Netflix"),
        (TVApp(id: "primevideo", name: "Prime Video"), "AmazonInstantVideo"),
        (TVApp(id: "youtube", name: "YouTube"), "YouTube")
    ]
    static var all: [TVApp] { known.map(\.app) }

    static func url(for id: String, services: URL) -> URL? {
        known.first { $0.app.id == id }.map { services.appendingPathComponent($0.name) }
    }

    /// The TV may know an app that it doesn't have. That answer names a store
    /// page after "installable".
    static func isInstalled(_ reply: VestelHTTP.Reply) -> Bool {
        reply.status == 200 &&
            !String(decoding: reply.body, as: UTF8.self).lowercased().contains("installable")
    }
}

@MainActor
final class VestelTVAdapter: TVControlling {
    static let virtualRemoteHelp =
        "Your TV isn’t accepting a phone remote. In the TV’s Settings, turn on Virtual Remote. It’s under Devices, Network or System. Then try again."
    static let noButtonsHelp =
        "This TV doesn’t take buttons from a phone. In the TV’s Settings, look for Virtual Remote under Devices, Network or System, and turn it on. If it isn’t there, Orbit can’t control this TV."
    static let namelessHelp =
        "This TV doesn’t say which TV it is, so Orbit can’t be sure to press buttons on the right one."

    private(set) var device: TVDevice
    var onStage: ((TVConnectionStage) -> Void)?
    private let expectedIdentity: String?
    private let http: VestelHTTP
    private let isReachable: @Sendable (String, UInt16) async -> Bool
    /// Who this session talks to.
    private var proof: String?
    /// Some of these TVs refuse for a moment after each answer. Orbit starts
    /// without a pause and learns how long this TV needs.
    private var pause: TimeInterval = 0
    private var lastAnswer: TimeInterval = 0
    private static let longestPause: TimeInterval = 0.4
    private var address: VestelButtonAddress?
    private var servicesURL: URL?
    private var knownApps: [TVApp]?
    private var generation = 0
    private var lastPress: Task<Void, Never>?
    private let eventEmitter = TVAdapterEventEmitter()

    var events: AsyncStream<TVAdapterEvent> { eventEmitter.stream }

    init(
        device: TVDevice, expectedIdentity: String? = nil, http: VestelHTTP = VestelHTTP(),
        isReachable: @escaping @Sendable (String, UInt16) async -> Bool = {
            await LocalTCPProbe.isReachable(host: $0, port: $1, timeout: 1)
        }
    ) {
        self.device = device
        self.expectedIdentity = expectedIdentity
        self.http = http
        self.isReachable = isReachable
    }

    func identify() async throws -> TVDevice { try await readTV().device }

    private func readTV() async throws -> VestelTV {
        guard let tv = await VestelTVReader.read(
            host: device.host, knownPort: device.port, http: http, isReachable: isReachable
        ) else {
            try Task.checkCancellation()
            throw TVControlError.unreachable
        }
        onStage?(.network)
        // Never press buttons on a different TV that took over this address.
        for expected in [expectedIdentity, TVReconnectIdentity.expectedID(for: device)] {
            if let expected, expected != tv.id { throw TVControlError.otherDevice }
        }
        return tv
    }

    func connect() async throws -> TVConnectionInfo {
        let epoch = generation
        address = nil
        let tv = try await readTV()
        try check(epoch)
        onStage?(.identity)
        guard let proof = tv.proof else { throw TVControlError.permissionDenied(Self.namelessHelp) }
        let found = try await buttonAddress(of: tv)
        try check(epoch)
        device = tv.device
        self.proof = proof
        address = found
        servicesURL = tv.servicesURL
        knownApps = nil
        return TVConnectionInfo(capabilities: device.capabilities)
    }

    /// Finds the address without pressing anything, and without ever reading
    /// the older one.
    private func buttonAddress(of tv: VestelTV) async throws -> VestelButtonAddress {
        let port = tv.servicesURL?.port ?? 56_789
        if port == 56_791 || port == 56_792 {
            guard await isReachable(tv.host, 56_791) else {
                throw TVControlError.permissionDenied(Self.virtualRemoteHelp)
            }
            return .older
        }

        guard let url = VestelButtonAddress.newer(port: port).url(host: tv.host) else {
            throw TVControlError.invalidResponse
        }
        let reply = try await send(URLRequest(url: url))
        switch reply.status {
        case 200..<300: return .newer(port: port)
        case 404: return .middle(port: port)
        case 401, 403: throw TVControlError.permissionDenied(Self.virtualRemoteHelp)
        default: throw TVControlError.invalidResponse
        }
    }

    func disconnect() async {
        generation += 1
        address = nil
        proof = nil
        servicesURL = nil
        knownApps = nil
    }

    /// One press at a time, in order: the TV handles a single request.
    func send(_ command: RemoteCommand) async throws {
        try await sendKey(try VestelWire.keyCode(command))
    }

    private func sendKey(_ code: Int) async throws {
        try await inOrder { [self] epoch in
            guard let address else { throw TVControlError.unreachable }
            let reply = try await press(VestelWire.press(code, at: address, host: device.host), epoch: epoch)
            try check(epoch)
            // The TV says OK even to presses it ignores. So OK means the
            // press arrived, and Orbit reports nothing about what it did.
            switch reply.status {
            case 200..<300: return
            case 401, 403: throw noLongerControllable(Self.virtualRemoteHelp)
            case 404: throw noLongerControllable(Self.noButtonsHelp)
            default: throw TVControlError.rejected(status: reply.status, message: "Your TV didn’t accept that button.")
            }
        }
    }

    private func inOrder<Value: Sendable>(
        _ work: @escaping @MainActor (_ epoch: Int) async throws -> Value
    ) async throws -> Value {
        let epoch = generation
        let previous = lastPress
        let sending = Task { @MainActor in
            await previous?.value
            try check(epoch)
            return try await work(epoch)
        }
        lastPress = Task { _ = await sending.result }
        return try await withTaskCancellationHandler { try await sending.value } onCancel: { sending.cancel() }
    }

    var delivery: TVDelivery { .acknowledged }

    func send(text: String) async throws { throw TVControlError.unsupported }

    /// Only the apps this TV says it has.
    func apps() async throws -> [TVApp] {
        guard let servicesURL else { throw TVControlError.unreachable }
        if let knownApps { return knownApps }
        var found: [TVApp] = []
        for app in VestelApps.all {
            guard let url = VestelApps.url(for: app.id, services: servicesURL) else { continue }
            let reply = try await inOrder { [self] _ in try await send(URLRequest(url: url)) }
            if VestelApps.isInstalled(reply) { found.append(app) }
        }
        // An empty answer isn't kept, so Try Again really asks again.
        if !found.isEmpty { knownApps = found }
        return found
    }

    func launch(app: TVApp) async throws {
        guard let servicesURL else { throw TVControlError.unreachable }
        guard let url = VestelApps.url(for: app.id, services: servicesURL) else { throw TVControlError.unsupported }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = Data()
        request.setValue("text/plain; charset=utf-8", forHTTPHeaderField: "Content-Type")
        let opening = request
        let reply = try await inOrder { [self] epoch in
            try await press(opening, epoch: epoch, timeout: 10)
        }
        guard (200..<300).contains(reply.status) else {
            throw TVControlError.rejected(status: reply.status, message: "Your TV didn’t open \(app.name).")
        }
    }

    /// The TV has one button that steps through its inputs, and none for
    /// going straight to one.
    func inputs() async throws -> [TVInput] { [TVInput(id: "source", name: "Source")] }

    func select(input: TVInput) async throws {
        guard input.id == "source" else { throw TVControlError.unsupported }
        try await sendKey(VestelWire.source)
    }

    /// Asks the TV who it is, right before each press. Buttons and identity
    /// live at different ports, so they can never share one connection. A TV
    /// that takes over the address between the two requests can't be noticed.
    private func confirmIdentity(_ epoch: Int) async throws {
        guard let proof, let port = device.port,
              let url = URL(string: "http://\(device.host):\(port)/dd.xml") else { throw TVControlError.unreachable }
        let reply = try await send(URLRequest(url: url), timeout: 2.5, whenRefused: .unreachable)
        try check(epoch)
        // An unreadable answer stops this press, but isn't another TV.
        guard let tv = VestelTV(host: device.host, port: port, reply: reply) else { throw TVControlError.invalidResponse }
        guard tv.proof == proof else {
            address = nil
            throw TVControlError.otherDevice
        }
    }

    private func check(_ epoch: Int) throws {
        try Task.checkCancellation()
        guard epoch == generation else { throw CancellationError() }
    }

    /// A TV without a working button address can still look fine when Orbit
    /// connects, because the older address can't be checked safely. The first
    /// press tells. Orbit then stops saying it's connected, and doesn't
    /// reconnect by itself, until the user tries again.
    private func noLongerControllable(_ help: String) -> TVControlError {
        address = nil
        eventEmitter.yield(.pairingRevoked(message: help))
        return .permissionDenied(help)
    }

    /// Reading the TV's description first also helps the sets that stop
    /// taking buttons until somebody does.
    private func press(_ request: URLRequest, epoch: Int, timeout: TimeInterval = 4) async throws -> VestelHTTP.Reply {
        try await send(request, timeout: timeout, verifying: epoch)
    }

    /// Sends again only when the TV refused the connection, because then
    /// nothing arrived. After a timeout it may have, and one press must never
    /// become two. Each new try asks again who is there.
    private func send(
        _ request: URLRequest, timeout: TimeInterval = 4, verifying epoch: Int? = nil,
        whenRefused refusal: TVControlError = .permissionDenied(VestelTVAdapter.virtualRemoteHelp)
    ) async throws -> VestelHTTP.Reply {
        let usual = pause
        for _ in 1...4 {
            if let epoch { try await confirmIdentity(epoch) }
            do {
                return try await sendOnce(request, timeout: timeout)
            } catch let error as URLError where error.code == .cannotConnectToHost {
                pause = min(max(pause * 2, 0.1), Self.longestPause)
            }
        }
        pause = usual
        throw refusal
    }

    private func sendOnce(_ request: URLRequest, timeout: TimeInterval) async throws -> VestelHTTP.Reply {
        let wait = lastAnswer + pause - ProcessInfo.processInfo.systemUptime
        if wait > 0 { try await Task.sleep(for: .seconds(wait)) }
        do {
            defer { lastAnswer = ProcessInfo.processInfo.systemUptime }
            return try await http.send(request, timeout: timeout)
        } catch {
            try Task.checkCancellation()
            switch (error as? URLError)?.code {
            case .cannotConnectToHost: throw error
            case .cancelled: throw CancellationError()
            default: throw TVControlError.unreachable
            }
        }
    }
}

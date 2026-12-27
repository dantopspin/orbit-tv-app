import Foundation
@preconcurrency import Network

/// Shared plumbing for searches that report TVs as they find them, so one
/// slow device or a long listening window never holds back the others.
enum TVDiscoveryStream {
    enum Outcome<Value: Sendable>: Sendable {
        case found(Value)
        /// Already handled. Trying again would not help.
        case skipped
        /// No answer. Worth one more try, because the TV may be waking up.
        case failed
    }

    /// Cancelling the task that reads the results cancels the work.
    static func make<Value: Sendable>(
        _ work: @escaping @Sendable (_ report: @escaping @Sendable (Value) -> Void) async -> Void
    ) -> AsyncStream<Value> {
        AsyncStream { continuation in
            let task = Task {
                await work { continuation.yield($0) }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// The first result that matches. The rest of the work is stopped right
    /// away, so a finished search never keeps contacting other TVs.
    static func first<Value: Sendable>(
        where matches: @escaping @Sendable (Value) -> Bool = { _ in true },
        from work: @escaping @Sendable (_ report: @escaping @Sendable (Value) -> Void) async -> Void
    ) async -> Value? {
        let (results, continuation) = AsyncStream<Value>.makeStream()
        let task = Task {
            await work { continuation.yield($0) }
            continuation.finish()
        }
        defer { task.cancel() }

        return await withTaskCancellationHandler {
            let result = await results.first(where: matches)
            return Task.isCancelled ? nil : result
        } onCancel: {
            task.cancel()
        }
    }

    /// Checks inputs as they arrive, at most `limit` at a time.
    static func check<Input: Sendable, Value: Sendable>(
        _ inputs: AsyncStream<Input>,
        limit: Int = 8,
        retryAfter: TimeInterval,
        using check: @escaping @Sendable (Input) async -> Outcome<Value>,
        report: @escaping @Sendable (Value) -> Void
    ) async {
        await withTaskGroup(of: Void.self) { group in
            var started = 0
            for await input in inputs {
                if started >= limit { await group.next() }
                started += 1
                group.addTask {
                    var outcome = await check(input)
                    if case .failed = outcome {
                        try? await Task.sleep(nanoseconds: UInt64(retryAfter * 1_000_000_000))
                        guard !Task.isCancelled else { return }
                        outcome = await check(input)
                    }
                    if case .found(let value) = outcome, !Task.isCancelled { report(value) }
                }
            }
        }
    }
}

enum AndroidTVBonjourScanner {
    private static let serviceType = "_androidtvremote2._tcp"

    static func stream(timeout: TimeInterval) -> AsyncStream<TVDevice> {
        TVDiscoveryStream.make { report in
            await TVDiscoveryStream.check(
                LocalBonjourBrowse.stream(
                    serviceType: serviceType, timeout: timeout, includeTXT: false
                ),
                retryAfter: timeout / 2,
                using: { advertisement in
                    await resolve(endpoint: advertisement.endpoint).map { .found($0) } ?? .failed
                },
                report: report
            )
        }
    }

    private static func resolve(
        endpoint: NWEndpoint
    ) async -> TVDevice? {
        let serviceName: String

        switch endpoint {
        case .service(let name, _, _, _):
            serviceName = name
        default:
            serviceName = "Android TV"
        }

        // Generic boxes resolve their mDNS records slower than TVs;
        // 2.0s keeps a reachable device from being dropped silently.
        guard let resolved = await EndpointResolver.resolve(
            endpoint: endpoint,
            timeout: 2.0
        ) else {
            return nil
        }

        return TVDevice(
            id: "androidtv-\(serviceName.lowercased())",
            name: serviceName,
            platform: .androidTV,
            host: resolved.host,
            port: Int(resolved.port),
            capabilities: [
                .directionalNavigation,
                .keyboard,
                .appLaunching,
                .touchpad,
                .power,
                .volume,
                .mute,
                .inputSelection,
                .playback,
                .channels
            ]
        )
    }
}

enum LocalTCPProbe {
    static func isReachable(
        host: String,
        port: UInt16,
        timeout: TimeInterval = 0.8
    ) async -> Bool {
        guard let nwPort = NWEndpoint.Port(
            rawValue: port
        ) else {
            return false
        }

        let endpoint = NWEndpoint.hostPort(
            host: NWEndpoint.Host(host),
            port: nwPort
        )

        guard case .open = await EndpointResolver.answer(endpoint: endpoint, timeout: timeout) else { return false }
        return true
    }

    /// One look at an address, in the terms Apple documents (TN3179).
    static func answer(host: String, port: UInt16, timeout: TimeInterval) async -> TVAddressAnswer {
        guard let port = NWEndpoint.Port(rawValue: port) else { return .silent }
        let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(host), port: port)
        switch await EndpointResolver.answer(endpoint: endpoint, timeout: timeout) {
        case .open: return .open
        case .refused: return .refused
        case .blocked(let reason): return reason
        case .none: return .silent
        }
    }

    /// Whether a device is there but keeps the port closed. An address
    /// nobody uses stays silent instead of refusing.
    static func refuses(host: String, port: UInt16, timeout: TimeInterval) async -> Bool {
        guard let port = NWEndpoint.Port(rawValue: port) else { return false }
        let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(host), port: port)
        guard case .refused = await EndpointResolver.answer(endpoint: endpoint, timeout: timeout) else { return false }
        return true
    }

    /// For the known TV protocol ports, stop at the first successful
    /// connection. Cancellation is propagated to the losing probes.
    static func anyReachable(
        host: String,
        ports: [UInt16],
        timeout: TimeInterval
    ) async -> Bool {
        await withTaskGroup(of: Bool.self) { group in
            for port in Set(ports) {
                group.addTask {
                    await isReachable(host: host, port: port, timeout: timeout)
                }
            }
            for await answered in group {
                if Task.isCancelled || answered {
                    group.cancelAll()
                    return answered && !Task.isCancelled
                }
            }
            return false
        }
    }

}

enum LocalHost {
    /// The address without the name of the network interface that iOS adds
    /// ("192.168.1.5%en0"), which no URL accepts. Nil outside the home.
    static func text(_ host: NWEndpoint.Host) -> String? {
        switch host {
        case .ipv4(let address):
            let bytes = [UInt8](address.rawValue)
            let isLocal = bytes[0] == 10 || (bytes[0] == 172 && (16...31).contains(bytes[1])) ||
                (bytes[0] == 192 && bytes[1] == 168) || (bytes[0] == 169 && bytes[1] == 254) ||
                (bytes[0] == 100 && (64...127).contains(bytes[1]))
            return isLocal ? bytes.map(String.init).joined(separator: ".") : nil
        case .ipv6(let address):
            if let mapped = address.asIPv4 { return text(.ipv4(mapped)) }
            // A link-local address only means something with its interface.
            let isPrivate = address.rawValue.first.map { $0 & 0xfe == 0xfc } ?? false
            return address.isLinkLocal || isPrivate ? String(describing: address) : nil
        default:
            return nil
        }
    }
}

private struct ResolvedEndpoint: Sendable {
    let host: String
    let port: UInt16
}

private enum EndpointResolver {
    enum Answer: Sendable {
        case open(ResolvedEndpoint?)
        case refused
        /// iOS didn't let the connection leave the iPhone.
        case blocked(TVAddressAnswer)
        case none
    }

    static func resolve(
        endpoint: NWEndpoint,
        timeout: TimeInterval
    ) async -> ResolvedEndpoint? {
        // A TV often has an IPv6 address as well. That one can change daily
        // and most TV services don't listen on it, so IPv4 goes first.
        if case .service = endpoint,
           case .open(let resolved?) = await answer(endpoint: endpoint, timeout: timeout, version: .v4) {
            return resolved
        }
        guard case .open(let resolved) = await answer(endpoint: endpoint, timeout: timeout) else { return nil }
        return resolved
    }

    static func answer(
        endpoint: NWEndpoint, timeout: TimeInterval, version: NWProtocolIP.Options.Version = .any
    ) async -> Answer {
        guard !Task.isCancelled else { return .none }
        let parameters = NWParameters.tcp
        (parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options)?.version = version
        let connection = NWConnection(to: endpoint, using: parameters)
        let gate = AdapterCallbackGate<Answer>()
        defer {
            connection.stateUpdateHandler = nil
            connection.cancel()
        }
        // iOS also says "denied" while its own question is still open, and
        // carries on by itself after a yes. So this counts only at the end.
        let blocked = BlockedReason()
        let answer = try? await gate.wait {
            gate.fail(after: timeout, with: TVControlError.unreachable)
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    gate.succeed(.open(resolvedEndpoint(for: connection, fallback: endpoint)))
                case .waiting(.posix(.ECONNREFUSED)), .failed(.posix(.ECONNREFUSED)):
                    // The device answered that the port is closed. Other
                    // waits (such as the Local Network prompt) can still clear.
                    gate.succeed(.refused)
                case .failed, .cancelled:
                    gate.succeed(.none)
                case .waiting:
                    blocked.note(connection.currentPath)
                default:
                    break
                }
            }
            connection.start(queue: resolveQueue)
        }
        if let answer { return answer }
        return blocked.reason.map { .blocked($0) } ?? .none
    }

    private final class BlockedReason: @unchecked Sendable {
        private let lock = NSLock()
        private var value: TVAddressAnswer?
        var reason: TVAddressAnswer? { lock.withLock { value } }

        func note(_ path: NWPath?) {
            guard let path else { return }
            let reason: TVAddressAnswer? = path.unsatisfiedReason == .localNetworkDenied ? .denied
                : path.status == .unsatisfied ? .noNetwork : nil
            lock.withLock { value = reason }
        }
    }

    private static let resolveQueue = DispatchQueue(label: "orbit.discovery.resolve")

    private static func resolvedEndpoint(
        for connection: NWConnection,
        fallback: NWEndpoint
    ) -> ResolvedEndpoint? {
        let candidates = [
            connection.currentPath?.remoteEndpoint,
            fallback
        ]

        for candidate in candidates {
            guard let candidate else { continue }

            if case .hostPort(
                let host,
                let port
            ) = candidate {
                // An announcement can name any address. Only ones inside the
                // home count.
                guard let local = LocalHost.text(host) else { return nil }
                return ResolvedEndpoint(host: local, port: port.rawValue)
            }
        }

        return nil
    }
}

/// Shared, cancellation-aware Bonjour browse used by discovery and
/// diagnostics; the browser is always released when the wait ends.
enum LocalBonjourBrowse {
    static func endpoints(serviceType: String, timeout: TimeInterval) async -> [NWEndpoint] {
        await advertisements(serviceType: serviceType, timeout: timeout, includeTXT: false).map(\.endpoint)
    }

    /// Each advertisement once, as soon as the system reports it.
    static func stream(
        serviceType: String, timeout: TimeInterval, includeTXT: Bool
    ) -> AsyncStream<BonjourAdvertisement> {
        TVDiscoveryStream.make { report in
            let batches = TVDiscoveryStream.make { (reportBatch: @escaping @Sendable ([BonjourAdvertisement]) -> Void) in
                _ = await advertisements(
                    serviceType: serviceType, timeout: timeout,
                    includeTXT: includeTXT, onChange: reportBatch
                )
            }
            var seen = Set<BonjourAdvertisement>()
            for await batch in batches {
                for advertisement in batch where seen.insert(advertisement).inserted {
                    report(advertisement)
                }
            }
        }
    }

    static func advertisements(
        serviceType: String, timeout: TimeInterval, includeTXT: Bool = true,
        onChange: (@Sendable ([BonjourAdvertisement]) -> Void)? = nil
    ) async -> [BonjourAdvertisement] {
        guard !Task.isCancelled else { return [] }
        let descriptor: NWBrowser.Descriptor = includeTXT
            ? .bonjourWithTXTRecord(type: serviceType, domain: nil)
            : .bonjour(type: serviceType, domain: nil)
        let browser = NWBrowser(for: descriptor, using: .tcp)
        let snapshot = BonjourBrowseSnapshot()
        let gate = AdapterCallbackGate<Void>()
        defer {
            browser.browseResultsChangedHandler = nil
            browser.stateUpdateHandler = nil
            browser.cancel()
        }

        _ = try? await gate.wait {
            gate.fail(after: timeout, with: TVControlError.unreachable)
            browser.browseResultsChangedHandler = { results, _ in
                let advertisements = results.map { result in
                    var attributes: [String: String] = [:]
                    if case .bonjour(let record) = result.metadata {
                        attributes = record.dictionary
                    }
                    return BonjourAdvertisement(endpoint: result.endpoint, attributes: attributes)
                }
                snapshot.update(advertisements)
                onChange?(advertisements)
            }
            browser.stateUpdateHandler = { state in
                switch state {
                case .failed, .cancelled: gate.succeed(())
                default: break
                }
            }
            browser.start(queue: browseQueue)
        }

        return Task.isCancelled ? [] : snapshot.advertisements
    }

    /// Whether iOS says that Orbit may not search the local network. Silence
    /// is not a no.
    static func isDenied(timeout: TimeInterval = 0.6) async -> Bool {
        guard !Task.isCancelled else { return false }
        let browser = NWBrowser(for: .bonjour(type: "_androidtvremote2._tcp", domain: nil), using: .tcp)
        let gate = AdapterCallbackGate<Bool>()
        defer {
            browser.stateUpdateHandler = nil
            browser.cancel()
        }
        let denied = try? await gate.wait {
            gate.fail(after: timeout, with: TVControlError.unreachable)
            browser.stateUpdateHandler = { state in
                switch state {
                case .waiting(.dns(DNSServiceErrorType(kDNSServiceErr_PolicyDenied))),
                     .failed(.dns(DNSServiceErrorType(kDNSServiceErr_PolicyDenied))):
                    gate.succeed(true)
                default: break
                }
            }
            browser.start(queue: browseQueue)
        }
        return denied ?? false
    }

    private static let browseQueue = DispatchQueue(label: "orbit.discovery.bonjour")
}

private final class BonjourBrowseSnapshot: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [BonjourAdvertisement] = []

    var advertisements: [BonjourAdvertisement] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    func update(_ advertisements: [BonjourAdvertisement]) {
        lock.lock()
        storage = advertisements
        lock.unlock()
    }
}


struct BonjourAdvertisement: Hashable, Sendable {
    let endpoint: NWEndpoint
    let attributes: [String: String]
}

/// Browse fixed service types through the system Bonjour daemon. A TXT
/// record is only a discovery hint, never proof of a TV's durable identity.
enum TVBonjourScanner {
    static let serviceTypes = [
        "_samsungmsf._tcp", "_lg-mrt._tcp", "_airplay._tcp", "_googlecast._tcp"
    ]

    static func platform(serviceType: String, attributes: [String: String]) -> TVPlatform? {
        switch serviceType {
        case "_samsungmsf._tcp": return .samsung
        case "_lg-mrt._tcp": return .lgWebOS
        case "_airplay._tcp", "_googlecast._tcp": break
        default: return nil
        }

        // Friendly names (fn, service name) are editable; do not infer a
        // manufacturer's platform from them. Generic model-only codes
        // without a recognized manufacturer may legitimately be missed.
        let fingerprint = attributes
            .filter { ["manufacturer", "model", "md"].contains($0.key.lowercased()) }
            .map { $0.value.lowercased() }
            .joined(separator: " ")
        let words = Set(fingerprint.split { !$0.isLetter && !$0.isNumber }.map(String.init))
        if fingerprint.contains("appletv") || fingerprint.contains("apple tv") ||
            fingerprint.contains("chromecast") || fingerprint.contains("google nest") ||
            words.contains("apple") { return nil }

        let samsung = words.contains("samsung")
        let lg = words.contains("lg") || fingerprint.contains("webos")
        guard samsung != lg else { return nil }
        return samsung ? .samsung : .lgWebOS
    }

    private struct Candidate: Sendable {
        let advertisement: BonjourAdvertisement
        let platform: TVPlatform
    }

    /// Bounds identity checks to one per address and 16 addresses in all.
    private actor IdentityProbeClaims {
        private var addresses = Set<String>()

        func claim(_ address: String) -> Bool {
            addresses.count < 16 && addresses.insert(address).inserted
        }

        func release(_ address: String) { addresses.remove(address) }
    }

    static func stream(timeout: TimeInterval) -> AsyncStream<TVDevice> {
        TVDiscoveryStream.make { report in
            let claims = IdentityProbeClaims()
            await TVDiscoveryStream.check(
                candidates(timeout: timeout),
                retryAfter: timeout / 2,
                using: { candidate in
                    guard let device = await resolve(candidate) else { return .failed }
                    // A TV can advertise several services. Ask it once.
                    let address = "\(device.platform.rawValue)|\(device.host)"
                    guard await claims.claim(address) else { return .skipped }
                    if let verified = await verify(device) { return .found(verified) }
                    await claims.release(address)
                    return .failed
                },
                report: report
            )
        }
    }

    private static func candidates(timeout: TimeInterval) -> AsyncStream<Candidate> {
        TVDiscoveryStream.make { report in
            await withTaskGroup(of: Void.self) { group in
                for serviceType in serviceTypes {
                    group.addTask {
                        // The manufacturers' own services name the platform
                        // by themselves. Only shared ones need their details.
                        let needsDetails = platform(serviceType: serviceType, attributes: [:]) == nil
                        var seen = Set<NWEndpoint>()
                        for await advertisement in LocalBonjourBrowse.stream(
                            serviceType: serviceType, timeout: timeout, includeTXT: needsDetails
                        ) {
                            guard let platform = platform(
                                serviceType: serviceType, attributes: advertisement.attributes
                            ), seen.insert(advertisement.endpoint).inserted else { continue }
                            report(Candidate(advertisement: advertisement, platform: platform))
                        }
                    }
                }
            }
        }
    }

    private static func resolve(_ candidate: Candidate) async -> TVDevice? {
        guard let endpoint = await EndpointResolver.resolve(
            endpoint: candidate.advertisement.endpoint, timeout: 2
        ), IPv4Address(endpoint.host) != nil, !Task.isCancelled else { return nil }
        let name: String
        if case .service(let serviceName, _, _, _) = candidate.advertisement.endpoint {
            name = serviceName
        } else {
            name = candidate.platform.displayName
        }
        let prefix = candidate.platform == .samsung ? "samsung" : "lg"
        return TVDevice(
            id: "\(prefix)-\(endpoint.host)", name: name, platform: candidate.platform,
            host: endpoint.host, port: candidate.platform == .samsung ? 8002 : 3001
        )
    }

    @MainActor
    private static func verify(_ device: TVDevice) async -> TVDevice? {
        guard !Task.isCancelled else { return nil }
        // Identity probes are non-pairing operations. Never use the AirPlay
        // or Cast port as a remote-control port or persist TXT identifiers.
        let identified: TVDevice?
        switch device.platform {
        case .samsung:
            identified = try? await SamsungTizenAdapter(device: device).identify()
        case .lgWebOS:
            identified = try? await LGWebOSAdapter(device: device).identify()
        default:
            return nil
        }
        guard !Task.isCancelled, let identified, identified.id != device.id else { return nil }
        return identified
    }
}


/// Finds Vizio TVs (Beta) by the service they announce.
enum VizioBonjourScanner {
    static func scan(timeout: TimeInterval) async -> [TVDevice] {
        let endpoints = await LocalBonjourBrowse.endpoints(serviceType: "_viziocast._tcp", timeout: timeout)
        guard !Task.isCancelled else { return [] }
        let hosts = await withTaskGroup(of: String?.self) { group in
            for endpoint in endpoints.prefix(6) {
                group.addTask {
                    await EndpointResolver.resolve(endpoint: endpoint, timeout: 1.5)?.host
                }
            }
            var hosts = Set<String>()
            for await host in group {
                if let host, SmartCastWire.validHost(host) { hosts.insert(host) }
            }
            return hosts
        }
        guard !Task.isCancelled else { return [] }
        return await withTaskGroup(of: TVDevice?.self) { group in
            for host in hosts {
                group.addTask { await VizioSmartCastAdapter.probe(host: host) }
            }
            var devices: [String: TVDevice] = [:]
            for await device in group {
                if let device, !Task.isCancelled { devices[device.id] = device }
            }
            return Array(devices.values)
        }
    }
}

/// A narrow, read-only scan for the current saved TV. The normal
/// discovery UI and Free/Pro selection flow remain separate.
enum TVReconnectDiscovery {
    /// Asks a TV that isn't saved yet who it is.
    @MainActor
    static func identify(_ device: TVDevice) async -> TVDevice? {
        switch device.platform {
        case .samsung: return try? await SamsungTizenAdapter(device: device).identify()
        case .androidTV: return try? await AndroidTVAdapter(device: device).identifyForSelection()
        case .lgWebOS: return try? await LGWebOSAdapter(device: device).identify()
        case .vestel: return try? await VestelTVAdapter(device: device).identify()
        case .panasonic: return try? await PanasonicVieraAdapter(device: device).identify()
        case .philips:
            let probe = PhilipsJointSpaceV1Adapter(device: device)
            let identified = try? await probe.identify()
            await probe.disconnect()
            return identified
        case .vizio:
            let probe = VizioSmartCastAdapter(device: device)
            let identified = try? await probe.identify()
            await probe.disconnect()
            return identified
        #if DEBUG
        case .roku: return try? await RokuAdapter(device: device).identify()
        #endif
        default: return nil
        }
    }

    @MainActor
    static func identify(
        candidate: TVDevice, expectedID: String, ports: AndroidTVPorts = AndroidTVPorts()
    ) async -> TVDevice? {
        guard !Task.isCancelled else { return nil }
        let identified: TVDevice?
        // Use an address-derived provisional input so the Samsung adapter
        // cannot return a supplied canonical ID when metadata omits identity.
        var probe = candidate
        switch candidate.platform {
        case .samsung:
            probe.id = "samsung-\(candidate.host)"
            identified = try? await SamsungTizenAdapter(device: probe).identify()
        case .lgWebOS:
            probe.id = "lg-\(candidate.host)"
            identified = try? await LGWebOSAdapter(device: probe).identify()
        case .androidTV:
            probe.id = "androidtv-\(candidate.host)"
            identified = try? await AndroidTVAdapter(device: probe, ports: ports).identifyForSelection()
        case .philips:
            probe.id = "philips-\(candidate.host)"
            let adapter = PhilipsJointSpaceV1Adapter(device: probe, expectedIdentity: expectedID)
            identified = try? await adapter.identify()
            await adapter.disconnect()
        case .vestel:
            probe.id = "vestel-\(candidate.host)"
            identified = try? await VestelTVAdapter(device: probe, expectedIdentity: expectedID).identify()
        case .panasonic:
            probe.id = "panasonic-\(candidate.host)"
            identified = try? await PanasonicVieraAdapter(device: probe, expectedIdentity: expectedID).identify()
        case .vizio:
            probe.id = "vizio-\(candidate.host)"
            let adapter = VizioSmartCastAdapter(device: probe, expectedIdentity: expectedID)
            identified = try? await adapter.identify()
            await adapter.disconnect()
        default: return nil
        }
        guard let identified, !Task.isCancelled,
              TVReconnectIdentity.matches(expectedID: expectedID, platform: candidate.platform, candidate: identified) else { return nil }
        return identified
    }

    static func find(saved: TVDevice, expectedID: String) async -> TVDevice? {
        guard !Task.isCancelled else { return nil }
        switch saved.platform {
        case .samsung, .lgWebOS:
            return await TVDiscoveryStream.first(where: {
                $0.host != saved.host &&
                    TVReconnectIdentity.matches(expectedID: expectedID, platform: saved.platform, candidate: $0)
            }, from: { report in
                for await device in TVBonjourScanner.stream(timeout: 3) { report(device) }
            })
        case .vestel:
            // The hardware address finds the TV again at its new address.
            return await TVDiscoveryStream.first(where: {
                TVReconnectIdentity.matches(expectedID: expectedID, platform: .vestel, candidate: $0)
            }, from: { report in
                let (replies, continuation) = AsyncStream<SSDPResponse>.makeStream()
                async let search: Void = {
                    _ = await SSDPScanner.scan(timeout: 3) { continuation.yield($0) }
                    continuation.finish()
                }()
                var checked: Set<String> = [saved.host]
                for await reply in replies where VestelTVReader.isWorthReading(reply) {
                    guard let host = reply.location.host, checked.insert(host).inserted else { continue }
                    if let tv = await VestelTVReader.read(reply) { report(tv.device) }
                }
                await search
            })
        case .panasonic:
            return await TVDiscoveryStream.first(where: {
                TVReconnectIdentity.matches(expectedID: expectedID, platform: .panasonic, candidate: $0)
            }, from: { report in
                let (replies, continuation) = AsyncStream<SSDPResponse>.makeStream()
                async let search: Void = {
                    _ = await SSDPScanner.scan(timeout: 3) { continuation.yield($0) }
                    continuation.finish()
                }()
                var checked: Set<String> = [saved.host]
                for await reply in replies where PanasonicReader.isWorthReading(reply) {
                    guard let host = reply.location.host, checked.insert(host).inserted else { continue }
                    if let device = await PanasonicReader.find(host: host) { report(device) }
                }
                await search
            })
        case .vizio:
            let devices = await VizioBonjourScanner.scan(timeout: 3)
            return devices.first { $0.host != saved.host && TVReconnectIdentity.matches(expectedID: expectedID, platform: .vizio, candidate: $0) }
        case .androidTV:
            return await findAndroidTV(
                saved: saved, expectedID: expectedID, announced: AndroidTVBonjourScanner.stream(timeout: 3)
            )
        default:
            return nil
        }
    }

    /// An announcement only says where to look. Names and addresses can be old
    /// or another TV's, so each candidate has to show the saved TV's key.
    static func findAndroidTV(
        saved: TVDevice, expectedID: String, announced: AsyncStream<TVDevice>,
        ports: @escaping @Sendable (String) -> AndroidTVPorts = { _ in AndroidTVPorts() }
    ) async -> TVDevice? {
        await TVDiscoveryStream.first { report in
            await TVDiscoveryStream.check(
                announced,
                limit: 4,
                retryAfter: 1,
                using: { candidate in
                    guard candidate.host != saved.host else { return .skipped }
                    return await identify(candidate: candidate, expectedID: expectedID, ports: ports(candidate.host))
                        .map { .found($0) } ?? .skipped
                },
                report: report
            )
        }
    }
}

import Foundation
@preconcurrency import Network

enum AndroidTVBonjourScanner {
    private static let serviceType = "_androidtvremote2._tcp"

    static func scan(
        timeout: TimeInterval = 1.8
    ) async -> [TVDevice] {
        let endpoints = await browseEndpoints(timeout: timeout)
        guard !Task.isCancelled else { return [] }

        return await withTaskGroup(
            of: TVDevice?.self,
            returning: [TVDevice].self
        ) { group in
            // A large LAN can advertise many services. Keep at most
            // eight connections in flight, replenishing as they finish.
            var remaining = endpoints.makeIterator()
            for _ in 0..<8 {
                guard let endpoint = remaining.next() else { break }
                group.addTask { await resolve(endpoint: endpoint) }
            }

            var devices: [TVDevice] = []
            for await device in group {
                if Task.isCancelled {
                    group.cancelAll()
                    break
                }
                if let device { devices.append(device) }
                if let endpoint = remaining.next() {
                    group.addTask { await resolve(endpoint: endpoint) }
                }
            }

            return devices
        }
    }

    private static func browseEndpoints(
        timeout: TimeInterval
    ) async -> [NWEndpoint] {
        await LocalBonjourBrowse.endpoints(serviceType: serviceType, timeout: timeout)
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

        return await EndpointResolver.resolve(
            endpoint: endpoint,
            timeout: timeout
        ) != nil
    }

    static func confirmReachability(
        alreadyReached: Bool, host: String, ports: [UInt16], timeout: TimeInterval
    ) async -> Bool {
        if alreadyReached { return !Task.isCancelled }
        return await anyReachable(host: host, ports: ports, timeout: timeout)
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

private struct ResolvedEndpoint: Sendable {
    let host: String
    let port: UInt16
}

private enum EndpointResolver {
    static func resolve(
        endpoint: NWEndpoint,
        timeout: TimeInterval
    ) async -> ResolvedEndpoint? {
        guard !Task.isCancelled else { return nil }
        let connection = NWConnection(to: endpoint, using: .tcp)
        let gate = AdapterCallbackGate<ResolvedEndpoint?>()
        defer {
            connection.stateUpdateHandler = nil
            connection.cancel()
        }
        return try? await gate.wait {
            gate.fail(after: timeout, with: TVControlError.unreachable)
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    gate.succeed(resolvedEndpoint(for: connection, fallback: endpoint))
                case .failed, .cancelled:
                    gate.succeed(nil)
                default:
                    break
                }
            }
            connection.start(queue: resolveQueue)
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
                return ResolvedEndpoint(
                    host: String(describing: host),
                    port: port.rawValue
                )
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

    static func advertisements(
        serviceType: String, timeout: TimeInterval, includeTXT: Bool = true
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
                snapshot.update(results.map { result in
                    var attributes: [String: String] = [:]
                    if case .bonjour(let record) = result.metadata {
                        attributes = record.dictionary
                    }
                    return BonjourAdvertisement(endpoint: result.endpoint, attributes: attributes)
                })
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


struct BonjourAdvertisement: Sendable {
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
        let serviceType: String
    }

    static func scan(timeout: TimeInterval) async -> [TVDevice] {
        let candidates = await withTaskGroup(of: [Candidate].self) { group in
            for serviceType in serviceTypes {
                group.addTask {
                    let advertisements = await LocalBonjourBrowse.advertisements(
                        serviceType: serviceType, timeout: timeout
                    )
                    return advertisements.compactMap { advertisement in
                        guard let platform = Self.platform(
                            serviceType: serviceType, attributes: advertisement.attributes
                        ) else { return nil }
                        return Candidate(advertisement: advertisement, platform: platform, serviceType: serviceType)
                    }
                }
            }
            var candidates: [Candidate] = []
            for await batch in group { candidates.append(contentsOf: batch) }
            return candidates
        }
        guard !Task.isCancelled else { return [] }

        // Prefer manufacturer-specific advertisements. Bound the number
        // of network probes and total concurrent connections on busy LANs.
        let ordered = candidates.sorted {
            let lhs = serviceTypes.firstIndex(of: $0.serviceType) ?? Int.max
            let rhs = serviceTypes.firstIndex(of: $1.serviceType) ?? Int.max
            if lhs != rhs { return lhs < rhs }
            return String(describing: $0.advertisement.endpoint) < String(describing: $1.advertisement.endpoint)
        }
        let resolved = await withTaskGroup(of: TVDevice?.self) { group in
            var remaining = ordered.prefix(8).makeIterator()
            for _ in 0..<8 {
                guard let candidate = remaining.next() else { break }
                group.addTask { await resolve(candidate) }
            }
            var devices: [TVDevice] = []
            for await device in group {
                if Task.isCancelled { group.cancelAll(); break }
                if let device { devices.append(device) }
                if let candidate = remaining.next() {
                    group.addTask { await resolve(candidate) }
                }
            }
            return devices
        }
        guard !Task.isCancelled else { return [] }

        // Resolve advertisements first and probe each manufacturer/address
        // only once even if it advertises both AirPlay and Cast.
        var seen = Set<String>()
        let unique = resolved.filter { seen.insert("\($0.platform.rawValue)|\($0.host)").inserted }
        return await withTaskGroup(of: TVDevice?.self) { group in
            var remaining = unique.makeIterator()
            for _ in 0..<8 {
                guard let device = remaining.next() else { break }
                group.addTask { await verify(device) }
            }
            var devices: [TVDevice] = []
            for await device in group {
                if Task.isCancelled { group.cancelAll(); break }
                if let device { devices.append(device) }
                if let candidate = remaining.next() {
                    group.addTask { await verify(candidate) }
                }
            }
            return devices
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


// Debug-only service browse; Release does not initiate SmartCast traffic.
enum VizioBonjourScanner {
    static func scan(timeout: TimeInterval) async -> [TVDevice] {
        #if DEBUG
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
        #else
        return []
        #endif
    }
}

/// A narrow, read-only scan for the current saved TV. The normal
/// discovery UI and Free/Pro selection flow remain separate.
enum TVReconnectDiscovery {
    @MainActor
    static func identify(candidate: TVDevice, expectedID: String) async -> TVDevice? {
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
            identified = try? await AndroidTVAdapter(device: probe).identifyForSelection()
        #if DEBUG
        case .philips:
            probe.id = "philips-\(candidate.host)"
            let adapter = PhilipsJointSpaceV1Adapter(device: probe, expectedIdentity: expectedID)
            identified = try? await adapter.identify()
            await adapter.disconnect()
        case .vizio:
            probe.id = "vizio-\(candidate.host)"
            let adapter = VizioSmartCastAdapter(device: probe, expectedIdentity: expectedID)
            identified = try? await adapter.identify()
            await adapter.disconnect()
        #endif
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
            let devices = await TVBonjourScanner.scan(timeout: 3)
            return devices.first {
                $0.host != saved.host &&
                    TVReconnectIdentity.matches(expectedID: expectedID, platform: saved.platform, candidate: $0)
            }
        #if DEBUG
        case .vizio:
            let devices = await VizioBonjourScanner.scan(timeout: 3)
            return devices.first { $0.host != saved.host && TVReconnectIdentity.matches(expectedID: expectedID, platform: .vizio, candidate: $0) }
        #endif
        case .androidTV:
            let devices = await AndroidTVBonjourScanner.scan(timeout: 3)
            guard !Task.isCancelled else { return nil }
            let candidates = devices.filter { $0.host != saved.host }.prefix(4)
            return await withTaskGroup(of: TVDevice?.self) { group in
                for candidate in candidates {
                    group.addTask {
                        await identify(candidate: candidate, expectedID: expectedID)
                    }
                }
                for await candidate in group {
                    if let candidate, !Task.isCancelled {
                        group.cancelAll()
                        return candidate
                    }
                }
                return nil
            }
        default:
            return nil
        }
    }
}

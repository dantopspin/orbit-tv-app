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
        guard !Task.isCancelled else { return [] }
        let browser = NWBrowser(for: .bonjour(type: serviceType, domain: nil), using: .tcp)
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
                snapshot.update(results.map(\.endpoint))
            }
            browser.stateUpdateHandler = { state in
                switch state {
                case .failed, .cancelled: gate.succeed(())
                default: break
                }
            }
            browser.start(queue: browseQueue)
        }

        return Task.isCancelled ? [] : snapshot.endpoints
    }

    private static let browseQueue = DispatchQueue(label: "orbit.discovery.bonjour")
}

private final class BonjourBrowseSnapshot: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [NWEndpoint] = []

    var endpoints: [NWEndpoint] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    func update(_ endpoints: [NWEndpoint]) {
        lock.lock()
        storage = endpoints
        lock.unlock()
    }
}

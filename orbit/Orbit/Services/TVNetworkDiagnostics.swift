import Foundation
@preconcurrency import Network

// Protocol-based TV network diagnostics.
//
// Every finding here comes from a device answering on the port its
// remote-control protocol is served on — behavior on the network, never
// a brand-name guess. A port is only listed when something actually
// accepted a TCP connection on it.

enum TVServiceKind: String, Sendable, CaseIterable, Hashable {
    // Android TV Remote protocol v2 (Remote Service >= 5.0, Google TV).
    case androidTVRemote
    case androidTVPairing
    case androidTVWake
    // Samsung Tizen WebSocket remote.
    case samsungTizen
    // LG webOS secure WebSocket remote.
    case lgWebOS
    // Roku External Control Protocol.
    case rokuECP
    // Fire TV app-control port.
    case fireTV
    // Vestel smart portal — the system inside many Daewoo, JVC,
    // Telefunken, Hitachi and similar sets.
    case vestelSmartPortal
    // Android debug bridge — common on generic TV boxes, not a remote
    // protocol by itself.
    case androidADB

    // What it means for the user when this port answered.
    var answerNote: String {
        switch self {
        case .androidTVRemote:
            return "Answered — this is the service Orbit uses to control a Google TV / Android TV."
        case .androidTVPairing:
            return "Answered — Orbit pairs with a Google TV / Android TV here."
        case .androidTVWake:
            return "Answered — the wake port, used to turn the TV on."
        case .samsungTizen:
            return "Answered — this is the service Orbit uses to control a Samsung TV."
        case .lgWebOS:
            return "Answered — this is the service Orbit uses to control an LG TV."
        case .vestelSmartPortal:
            return "Answered — a Vestel-system TV (Daewoo, JVC, Telefunken…). Orbit can’t control these yet."
        case .rokuECP:
            return "Answered — a Roku device. Orbit can’t control Roku yet."
        case .fireTV:
            return "Answered — a Fire TV device. Orbit can’t control Fire TV yet."
        case .androidADB:
            return "Answered — an Android device’s debug port, not a remote control."
        }
    }

    // What it likely means for the user when this port did NOT answer.
    var failureExplanation: String {
        switch self {
        case .androidTVRemote:
            return "Nothing answered. That usually means this isn’t a Google TV / Android TV — or it’s off, asleep, or on a different network."
        case .androidTVPairing:
            return "Nothing answered on the pairing port. If the remote port answered, the TV may just need to be awake — try again."
        case .androidTVWake:
            return "The wake port doesn’t answer on many TVs. That’s normal and doesn’t block a connection."
        case .samsungTizen:
            return "Nothing answered. That usually means this isn’t a Samsung TV — or the TV is off, asleep, or on a different network."
        case .lgWebOS:
            return "Nothing answered. That usually means this isn’t an LG TV — or the TV is off, asleep, or on a different network."
        case .vestelSmartPortal:
            return "Nothing answered. Only Vestel-system TVs (Daewoo, JVC, Telefunken…) use this port."
        case .rokuECP:
            return "Nothing answered. Only Roku devices use this port."
        case .fireTV:
            return "Nothing answered. Only Fire TV devices use this port."
        case .androidADB:
            return "Nothing answered. Only some Android boxes open this port; it isn’t needed to connect."
        }
    }

    var meaning: String {
        switch self {
        case .androidTVRemote:
            return "Android TV remote service (v2)"
        case .androidTVPairing:
            return "Android TV pairing service (v2)"
        case .androidTVWake:
            return "Android TV wake port"
        case .samsungTizen:
            return "Samsung Tizen remote"
        case .lgWebOS:
            return "LG webOS remote"
        case .rokuECP:
            return "Roku ECP"
        case .fireTV:
            return "Fire TV app control"
        case .vestelSmartPortal:
            return "Vestel smart portal"
        case .androidADB:
            return "Android device (debug port)"
        }
    }
}

struct TVServiceFinding: Identifiable, Sendable, Hashable {
    var id: String { String(port) }
    let port: UInt16
    let kind: TVServiceKind
}

struct TVDiagnosticsReport: Sendable, Equatable {
    let host: String
    let openFindings: [TVServiceFinding]
    let probedPortCount: Int
    let legacyAndroidTVServices: Int

    // Short headline shown as the connection error.
    let headline: String
    // One extra hint sentence, or nil.
    let detail: String?
}

enum TVNetworkDiagnostics {
    // Ports probed for a manual address, ordered by protocol family.
    static let servicePorts: [(port: UInt16, kind: TVServiceKind)] = [
        (6466, .androidTVRemote),
        (6467, .androidTVPairing),
        (6465, .androidTVWake),
        (8002, .samsungTizen),
        (8001, .samsungTizen),
        (3001, .lgWebOS),
        (3000, .lgWebOS),
        (1925, .vestelSmartPortal),
        (1926, .vestelSmartPortal),
        (8060, .rokuECP),
        (8080, .fireTV),
        (5555, .androidADB)
    ]

    // The note shown for one row. Special case: when the Android remote
    // service answered but the wake port didn't, the TV is reachable and
    // may simply be asleep — say so instead of the generic wake note.
    static func note(
        for kind: TVServiceKind,
        answered: Bool,
        remoteServiceAnswered: Bool
    ) -> String {
        if !answered,
            kind == .androidTVWake,
            remoteServiceAnswered {
            return "The TV answered its remote port but not the wake port — it may just be asleep. Power the TV on, then try again."
        }
        return answered
            ? kind.answerNote : kind.failureExplanation
    }

    // Reruns ONLY the probes that found nothing last time, merges the
    // results with what already answered, and reclassifies.
    static func reprobe(
        previous: TVDiagnosticsReport
    ) async -> TVDiagnosticsReport {
        let previouslyOpen = Set(previous.openFindings.map(\.port))
        var openPorts = previous.openFindings.map(\.port)
        var openKinds = previous.openFindings.map(\.kind)

        for (port, kind) in servicePorts
        where !previouslyOpen.contains(port) {
            if await LocalTCPProbe.isReachable(
                host: previous.host,
                port: port,
                timeout: 1.2
            ) {
                openPorts.append(port)
                openKinds.append(kind)
            }
        }

        // classify reports findings in the order given, so keep the
        // canonical probe order for the merged set.
        let order = Dictionary(
            uniqueKeysWithValues: servicePorts.enumerated().map {
                ($0.element.port, $0.offset)
            }
        )
        let merged = zip(openPorts, openKinds)
            .sorted { order[$0.0, default: 0] < order[$1.0, default: 0] }

        let legacyCount = await countLegacyAndroidTVServices()

        return classify(
            host: previous.host,
            openPorts: merged.map(\.0),
            openKinds: merged.map(\.1),
            probedPortCount: previous.probedPortCount,
            legacyAndroidTVServices: legacyCount
        )
    }

    // One row per protocol family, in probe order, with the ports
    // probed for it — the shape the diagnostics UI renders.
    static var serviceRows: [(kind: TVServiceKind, ports: [UInt16])] {
        var order: [TVServiceKind] = []
        var portsByKind: [TVServiceKind: [UInt16]] = [:]
        for (port, kind) in servicePorts {
            if portsByKind[kind] == nil {
                order.append(kind)
                portsByKind[kind] = []
            }
            portsByKind[kind]?.append(port)
        }
        return order.map { ($0, portsByKind[$0] ?? []) }
    }

    static func probe(host: String) async -> TVDiagnosticsReport {
        var openPorts: [UInt16] = []
        var openKinds: [TVServiceKind] = []

        for (port, kind) in servicePorts {
            if await LocalTCPProbe.isReachable(
                host: host,
                port: port,
                timeout: 1.2
            ) {
                openPorts.append(port)
                openKinds.append(kind)
            }
        }

        let legacyCount = await countLegacyAndroidTVServices()

        return classify(
            host: host,
            openPorts: openPorts,
            openKinds: openKinds,
            probedPortCount: servicePorts.count,
            legacyAndroidTVServices: legacyCount
        )
    }

    // Pure classification so tests can simulate every outcome without a
    // network. Real-device behavior is validated separately, on hardware.
    static func classify(
        host: String,
        openPorts: [UInt16],
        openKinds: [TVServiceKind],
        probedPortCount: Int,
        legacyAndroidTVServices: Int
    ) -> TVDiagnosticsReport {
        let findings = zip(openPorts, openKinds)
            .map { TVServiceFinding(port: $0, kind: $1) }

        let hasAndroidRemote = findings.contains {
            $0.kind == .androidTVRemote || $0.kind == .androidTVPairing
        }
        let hasSamsung = findings.contains { $0.kind == .samsungTizen }
        let hasLG = findings.contains { $0.kind == .lgWebOS }
        let hasVestel = findings.contains {
            $0.kind == .vestelSmartPortal
        }
        let hasRoku = findings.contains { $0.kind == .rokuECP }
        let hasFireTV = findings.contains { $0.kind == .fireTV }
        let hasADB = findings.contains { $0.kind == .androidADB }

        let headline: String
        let detail: String?

        if hasAndroidRemote {
            headline =
                "An Android TV / Google TV device answered at this address, but Orbit couldn’t connect. It may still have been waking up — try connecting again in a few seconds."
            detail = nil
        } else if hasSamsung {
            headline =
                "A Samsung Tizen TV answered, but Orbit couldn’t complete pairing at that address. Make sure the TV is awake and any on-screen request is accepted."
            detail = nil
        } else if hasLG {
            headline =
                "An LG webOS TV answered, but Orbit couldn’t complete pairing at that address. Make sure the TV is awake and accept any on-screen request."
            detail = nil
        } else if hasVestel {
            headline =
                "This TV answers on Vestel’s smart-TV portal. TVs on that system — many Daewoo, JVC, Telefunken and Hitachi models — can’t be controlled by Orbit yet."
            detail =
                "Orbit currently supports Samsung Tizen, LG webOS and Google TV / Android TV."
        } else if hasRoku {
            headline =
                "A Roku device answered at this address. Orbit can’t control Roku in this version."
            detail =
                "Orbit currently supports Samsung Tizen, LG webOS and Google TV / Android TV."
        } else if hasFireTV {
            headline =
                "A Fire TV device answered at this address. Orbit can’t control Fire TV in this version."
            detail =
                "Orbit currently supports Samsung Tizen, LG webOS and Google TV / Android TV."
        } else if hasADB {
            headline =
                "An Android device answered, but its remote service didn’t respond. Wake the device, give it a few seconds, and try again."
            detail =
                "Generic TV boxes need the Android TV Remote Service installed to be controllable."
        } else if legacyAndroidTVServices > 0 {
            headline =
                "Orbit found a device on your network speaking an older Android TV remote protocol. That protocol isn’t supported by this version."
            detail = nil
        } else {
            headline =
                "No TV services answered at that address. Check the address, and that the TV is on, awake, and connected to the same Wi-Fi."
            detail =
                "If your router has an “access isolation” or “guest network” setting, turn it off for the TV."
        }

        return TVDiagnosticsReport(
            host: host,
            openFindings: findings,
            probedPortCount: probedPortCount,
            legacyAndroidTVServices: legacyAndroidTVServices,
            headline: headline,
            detail: detail
        )
    }

    // Counts devices announcing the LEGACY Android TV remote protocol
    // (v1, "_androidtvremote._tcp") anywhere on the network. Orbit speaks
    // only v2; this count is diagnostics-only and needs the matching
    // NSBonjourServices declaration in Info.plist to ever return > 0.
    static func countLegacyAndroidTVServices(
        timeout: TimeInterval = 1.2
    ) async -> Int {
        await withCheckedContinuation { continuation in
            let queue = DispatchQueue(
                label: "orbit.diagnostics.legacybonjour"
            )
            let browser = NWBrowser(
                for: .bonjour(
                    type: "_androidtvremote._tcp",
                    domain: nil
                ),
                using: .tcp
            )
            let session = LegacyBonjourCountSession(
                browser: browser,
                continuation: continuation
            )

            browser.browseResultsChangedHandler = {
                results,
                _ in
                session.update(count: results.count)
            }

            browser.stateUpdateHandler = { state in
                switch state {
                case .failed, .cancelled:
                    session.finish()
                default:
                    break
                }
            }

            browser.start(queue: queue)

            queue.asyncAfter(deadline: .now() + timeout) {
                session.finish()
            }
        }
    }
}

private final class LegacyBonjourCountSession: @unchecked Sendable {
    private let lock = NSLock()
    private let browser: NWBrowser
    private var continuation:
        CheckedContinuation<Int, Never>?
    private var count = 0
    private var finished = false

    init(
        browser: NWBrowser,
        continuation: CheckedContinuation<Int, Never>
    ) {
        self.browser = browser
        self.continuation = continuation
    }

    func update(count: Int) {
        lock.lock()
        defer { lock.unlock() }

        guard !finished else { return }
        self.count = max(self.count, count)
    }

    func finish() {
        lock.lock()

        guard !finished else {
            lock.unlock()
            return
        }

        finished = true
        let count = self.count
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()

        browser.cancel()
        continuation?.resume(returning: count)
    }
}

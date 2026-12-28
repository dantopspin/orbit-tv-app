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
    // Ports 1925 and 1926. Philips TVs serve JointSpace here and other
    // portal systems reuse them, so an answer never proves the maker.
    case tvPortal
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
        case .tvPortal:
            return "Answered — some Philips and other smart TVs use this port. Orbit can only try the older Philips ones, in Beta."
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
        case .tvPortal:
            return "Nothing answered. Some Philips and other smart TVs use this port."
        case .rokuECP:
            return "Nothing answered. Only Roku devices use this port."
        case .fireTV:
            return "Nothing answered. Only Fire TV devices use this port."
        case .androidADB:
            return "Nothing answered. Only some Android boxes open this port; it isn’t needed to connect."
        }
    }

    // What it means when the device answered that this port is closed.
    var closedExplanation: String {
        switch self {
        case .androidTVRemote, .androidTVPairing:
            return "Closed. The device is on, but this service isn’t running on it. Orbit needs it to control an Android TV."
        case .androidTVWake, .androidADB:
            return "Closed. That’s normal, and it isn’t needed to connect."
        case .samsungTizen, .lgWebOS, .rokuECP, .fireTV, .tvPortal:
            return "Closed. The device is on, but it doesn’t offer this service."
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
        case .tvPortal:
            return "Smart TV portal"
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
    /// Ports where the device itself said "closed". That is an answer:
    /// it is on and reachable, and only that service is missing.
    var closedPorts: Set<UInt16> = []
    let probedPortCount: Int
    let legacyAndroidTVServices: Int

    // Short headline shown as the connection error.
    let headline: String
    // One extra hint sentence, or nil.
    let detail: String?
}

enum TVNetworkDiagnostics {
    static let supportedTVs =
        "Orbit works with Samsung, LG, Google TV and Android TV. Vizio, older Philips and Panasonic, and Vestel-made TVs are in Beta."

    // Ports probed for a manual address, ordered by protocol family.
    static let servicePorts: [(port: UInt16, kind: TVServiceKind)] = [
        (6466, .androidTVRemote),
        (6467, .androidTVPairing),
        (6465, .androidTVWake),
        (8002, .samsungTizen),
        (8001, .samsungTizen),
        (3001, .lgWebOS),
        (3000, .lgWebOS),
        (1925, .tvPortal),
        (1926, .tvPortal),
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
        closed: Bool = false,
        remoteServiceAnswered: Bool
    ) -> String {
        if !answered,
            kind == .androidTVWake,
            remoteServiceAnswered {
            return "The TV answered its remote port but not the wake port — it may just be asleep. Power the TV on, then try again."
        }
        if answered { return kind.answerNote }
        return closed ? kind.closedExplanation : kind.failureExplanation
    }

    // Reruns ONLY the probes that found nothing last time, merges the
    // results with what already answered, and reclassifies.
    static func reprobe(
        previous: TVDiagnosticsReport
    ) async -> TVDiagnosticsReport {
        await probe(host: previous.host, alreadyOpen: Set(previous.openFindings.map(\.port)))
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

    typealias Look = @Sendable (_ host: String, _ port: UInt16, _ timeout: TimeInterval) async -> TVAddressAnswer

    /// A device can take seconds to answer while its Wi-Fi is waking or
    /// weak: an X96Q PRO box needed up to 4.9 seconds for a ping.
    static let patientTimeout: TimeInterval = 5

    static func probe(
        host: String,
        alreadyOpen: Set<UInt16> = [],
        look: @escaping Look = { await LocalTCPProbe.answer(host: $0, port: $1, timeout: $2) },
        legacyServices: @escaping @Sendable () async -> Int = { await countLegacyAndroidTVServices() }
    ) async -> TVDiagnosticsReport {
        // One patient look runs beside the quick ones, so it costs hardly
        // any extra time. It ends early when a quick one gets an answer.
        async let patient = look(host, 6466, patientTimeout)
        async let legacyCount = legacyServices()
        var answers = await probePorts(
            host: host, ports: servicePorts.map(\.port).filter { !alreadyOpen.contains($0) }
        ) { await look($0, $1, 1.2) }
        for port in alreadyOpen { answers[port] = .open }
        if !answers.values.contains(where: { $0 == .open || $0 == .refused }) {
            answers[6466] = await patient
        }

        let findings = servicePorts.filter { answers[$0.port] == .open }
        let closed = Set(answers.filter { $0.value == .refused }.keys)
        var report = classify(
            host: host,
            openPorts: findings.map(\.port),
            openKinds: findings.map(\.kind),
            probedPortCount: servicePorts.count,
            legacyAndroidTVServices: await legacyCount,
            // An address that is off or unused stays silent instead.
            deviceIsOn: !findings.isEmpty || !closed.isEmpty
        )
        report.closedPorts = closed
        return report
    }

    /// Run at most four probes at once; the order in which connections
    /// finish doesn't matter to the report.
    static func probePorts(
        host: String,
        ports: [UInt16],
        probe: @escaping @Sendable (String, UInt16) async -> TVAddressAnswer
    ) async -> [UInt16: TVAddressAnswer] {
        await withTaskGroup(of: (UInt16, TVAddressAnswer).self) { group in
            var remaining = Array(Set(ports)).sorted().makeIterator()
            for _ in 0..<4 {
                guard let port = remaining.next(), !Task.isCancelled else { break }
                group.addTask { (port, await probe(host, port)) }
            }
            var answers: [UInt16: TVAddressAnswer] = [:]
            for await (port, answer) in group {
                if Task.isCancelled {
                    group.cancelAll()
                    break
                }
                answers[port] = answer
                if let next = remaining.next() {
                    group.addTask { (next, await probe(host, next)) }
                }
            }
            return answers
        }
    }

    // Pure classification so tests can simulate every outcome without a
    // network. Real-device behavior is validated separately, on hardware.
    static func classify(
        host: String,
        openPorts: [UInt16],
        openKinds: [TVServiceKind],
        probedPortCount: Int,
        legacyAndroidTVServices: Int,
        deviceIsOn: Bool = false
    ) -> TVDiagnosticsReport {
        let findings = zip(openPorts, openKinds)
            .map { TVServiceFinding(port: $0, kind: $1) }

        let hasAndroidRemote = findings.contains {
            $0.kind == .androidTVRemote || $0.kind == .androidTVPairing
        }
        let hasSamsung = findings.contains { $0.kind == .samsungTizen }
        let hasLG = findings.contains { $0.kind == .lgWebOS }
        let hasPortal = findings.contains {
            $0.kind == .tvPortal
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
        } else if hasPortal {
            headline =
                "A smart TV answered at this address, but not with a remote service Orbit can use yet."
            detail =
                supportedTVs
        } else if hasRoku {
            headline =
                "A Roku device answered at this address. Orbit can’t control Roku in this version."
            detail =
                supportedTVs
        } else if hasFireTV {
            headline =
                "A Fire TV device answered at this address. Orbit can’t control Fire TV in this version."
            detail =
                supportedTVs
        } else if hasADB {
            headline =
                "An Android device is on at this address, but its remote service isn’t running. Restart the device, and check in its app settings that Android TV Remote Service is enabled."
            detail =
                "Some boxes don’t include that service or never start it. Orbit can’t control those over Wi-Fi."
        } else if deviceIsOn, legacyAndroidTVServices > 0 {
            headline =
                "A device is on at this address, and your network has a box with an older Android TV remote service. Orbit can’t control those in this version."
            detail = nil
        } else if deviceIsOn {
            headline =
                "A device is on at this address, but it isn’t running a remote service Orbit can use. If it’s an Android TV box, restart it, and check in its app settings that Android TV Remote Service is enabled."
            detail =
                "Some boxes never start that service, even when it’s enabled. If Google’s own Google TV app can’t find yours either, the cause is in the box."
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
        await LocalBonjourBrowse.endpoints(
            serviceType: "_androidtvremote._tcp",
            timeout: timeout
        ).count
    }
}

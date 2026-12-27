import Foundation
import Darwin

struct SSDPResponse: Hashable, Sendable {
    let location: URL
    let usn: String?
    let searchTarget: String?
    let server: String?

    var platformHint: TVPlatform? {
        let fingerprint = [
            usn,
            searchTarget,
            server,
            location.absoluteString
        ]
        .compactMap { $0 }
        .joined(separator: " ")
        .lowercased()

        if fingerprint.contains("roku") {
            return .roku
        }

        if fingerprint.contains("samsung") {
            return .samsung
        }

        if fingerprint.contains("webos") ||
            fingerprint.contains("lge") ||
            fingerprint.contains("lg electronics") {
            return .lgWebOS
        }

        if fingerprint.contains("firetv") ||
            fingerprint.contains("fire tv") {
            return .fireTV
        }

        return nil
    }

    var canonicalUSN: String? {
        guard let usn else { return nil }

        let trimmed = usn.trimmingCharacters(
            in: .whitespacesAndNewlines
        )

        guard !trimmed.isEmpty else {
            return nil
        }

        if let separator = trimmed.range(of: "::") {
            return String(trimmed[..<separator.lowerBound])
                .lowercased()
        }

        return trimmed.lowercased()
    }

    /// The largest reply Orbit reads. Real ones are a few hundred bytes.
    static let largestReply = 4_096

    /// A reply counts only when the device talks about itself. Anything on the
    /// network can answer, and must not send Orbit to another address.
    static func reply(_ data: Data, from sender: String) -> SSDPResponse? {
        guard data.count <= largestReply, let response = parse(data: data),
              response.location.scheme?.lowercased() == "http",
              response.location.user == nil, response.location.password == nil,
              response.location.host == sender, LocalTVTrust.isPrivateIPv4(sender) else { return nil }
        return response
    }

    static func parse(data: Data) -> SSDPResponse? {
        guard let text = String(
            data: data,
            encoding: .utf8
        ) else {
            return nil
        }

        var headers: [String: String] = [:]

        for rawLine in text.components(
            separatedBy: .newlines
        ) {
            let line = rawLine.trimmingCharacters(
                in: .whitespacesAndNewlines
            )

            guard let separator = line.firstIndex(
                of: ":"
            ) else {
                continue
            }

            let name = String(line[..<separator])
                .trimmingCharacters(
                    in: .whitespacesAndNewlines
                )
                .lowercased()

            let valueStart = line.index(
                after: separator
            )
            let value = String(line[valueStart...])
                .trimmingCharacters(
                    in: .whitespacesAndNewlines
                )

            if !name.isEmpty,
               !value.isEmpty, headers[name] == nil {
                headers[name] = value
            }
        }

        guard let locationString = headers["location"],
              let location = URL(
                  string: locationString
              ) else {
            return nil
        }

        return SSDPResponse(
            location: location,
            usn: headers["usn"],
            searchTarget: headers["st"],
            server: headers["server"]
        )
    }
}

enum SSDPScanner {
    private static let multicastAddress = "239.255.255.250"
    private static let multicastPort: UInt16 = 1900

    /// Reports every different reply as it arrives. One TV answers several
    /// times, and not every reply names its brand, so none may replace another.
    /// Returns whether the search could be sent at all.
    static func scan(
        timeout: TimeInterval,
        onResponse: @escaping @Sendable (SSDPResponse) -> Void
    ) async -> Bool {
        let worker = Task.detached(priority: .userInitiated) {
            scanBlocking(timeout: timeout, onResponse: onResponse)
        }
        return await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    private static func scanBlocking(
        timeout: TimeInterval,
        onResponse: (SSDPResponse) -> Void
    ) -> Bool {
        guard !Task.isCancelled else {
            return false
        }
        let socketFD = Darwin.socket(
            AF_INET,
            SOCK_DGRAM,
            IPPROTO_UDP
        )

        guard socketFD >= 0 else {
            return false
        }

        defer {
            Darwin.close(socketFD)
        }

        var receiveTimeout = timeval(tv_sec: 0, tv_usec: 200_000)
        let timeoutConfigured = withUnsafePointer(to: &receiveTimeout) { pointer in
            Darwin.setsockopt(
                socketFD,
                SOL_SOCKET,
                SO_RCVTIMEO,
                pointer,
                socklen_t(MemoryLayout<timeval>.size)
            )
        }

        guard timeoutConfigured == 0 else {
            return false
        }

        var destination = sockaddr_in()
        destination.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        destination.sin_family = sa_family_t(AF_INET)
        destination.sin_port = in_port_t(multicastPort).bigEndian

        guard inet_pton(
            AF_INET,
            multicastAddress,
            &destination.sin_addr
        ) == 1 else {
            return false
        }

        var multicastSendSucceeded =
            sendSearches(
                socketFD: socketFD,
                destination: &destination
            )

        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        var nextSearchDate = ProcessInfo.processInfo.systemUptime + 1.5
        var seen = Set<SSDPResponse>()
        // One byte more than allowed, so a longer reply is noticed.
        var buffer = [UInt8](repeating: 0, count: SSDPResponse.largestReply + 1)

        while !Task.isCancelled && ProcessInfo.processInfo.systemUptime < deadline {
            let now = ProcessInfo.processInfo.systemUptime

            if now >= nextSearchDate {
                multicastSendSucceeded =
                    sendSearches(
                        socketFD: socketFD,
                        destination: &destination
                    ) ||
                    multicastSendSucceeded

                nextSearchDate =
                    now + 1.5
            }
            var source = sockaddr_storage()
            var sourceLength = socklen_t(MemoryLayout<sockaddr_storage>.size)

            let received: Int = buffer.withUnsafeMutableBytes { bytes in
                withUnsafeMutablePointer(to: &source) { pointer in
                    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                        Darwin.recvfrom(
                            socketFD,
                            bytes.baseAddress,
                            bytes.count,
                            0,
                            address,
                            &sourceLength
                        )
                    }
                }
            }

            if received > 0 {
                let data = Data(buffer.prefix(received))

                // The cap keeps a noisy network from growing this forever.
                if let sender = address(of: source),
                   let response = SSDPResponse.reply(data, from: sender),
                   seen.count < 512, seen.insert(response).inserted {
                    onResponse(response)
                }

                continue
            }

            if received < 0,
               errno != EAGAIN,
               errno != EWOULDBLOCK {
                break
            }
        }

        return multicastSendSucceeded
    }

    private static func address(of source: sockaddr_storage) -> String? {
        guard source.ss_family == sa_family_t(AF_INET) else { return nil }
        var ip = withUnsafeBytes(of: source) { $0.loadUnaligned(as: sockaddr_in.self).sin_addr }
        var text = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        guard inet_ntop(AF_INET, &ip, &text, socklen_t(INET_ADDRSTRLEN)) != nil else { return nil }
        return String(cString: text)
    }

    private static func sendSearches(
        socketFD: Int32,
        destination: inout sockaddr_in
    ) -> Bool {
        var anySendSucceeded = false

        for searchTarget in [
            "roku:ecp",
            "ssdp:all",
            // Some TVs, Vestel's among them, may only answer their own question.
            "urn:dial-multiscreen-org:service:dial:1"
        ] {
            let request = [
                "M-SEARCH * HTTP/1.1",
                "HOST: \(multicastAddress):\(multicastPort)",
                "MAN: \"ssdp:discover\"",
                "MX: 1",
                "ST: \(searchTarget)",
                "",
                ""
            ].joined(separator: "\r\n")

            guard let data =
                    request.data(
                        using: .utf8
                    ) else {
                continue
            }

            let sent: Int =
                data.withUnsafeBytes { bytes in
                    withUnsafePointer(
                        to: &destination
                    ) { pointer in
                        pointer.withMemoryRebound(
                            to: sockaddr.self,
                            capacity: 1
                        ) { address in
                            Darwin.sendto(
                                socketFD,
                                bytes.baseAddress,
                                bytes.count,
                                0,
                                address,
                                socklen_t(
                                    MemoryLayout<
                                        sockaddr_in
                                    >.size
                                )
                            )
                        }
                    }
                }

            if sent == data.count {
                anySendSucceeded = true
            }
        }

        return anySendSucceeded
    }
}


enum TVWakeResult: Equatable, Sendable {
    case sent
    case noAddress
    case broadcastNotPermitted
    case failed
    case cancelled
}

/// One bounded best-effort broadcast round, only requested for a saved
/// identity by a user reconnect. The OS enforces the real-device multicast
/// entitlement. No entitlement is added or bypassed here.
actor TVWakeOnLAN {
    static let shared = TVWakeOnLAN()

    static func magicPacket(address: String) -> Data? {
        guard let bytes = TVMACAddress.bytes(address) else { return nil }
        var data = Data(repeating: 0xff, count: 6)
        for _ in 0..<16 { data.append(contentsOf: bytes) }
        return data
    }

    static func refusal(_ code: Int32) -> Bool {
        [EACCES, EPERM, ENETUNREACH, EHOSTUNREACH].contains(code)
    }

    func wake(addresses: [String]) -> TVWakeResult {
        guard !Task.isCancelled else { return .cancelled }
        let packets = (TVMACAddress.normalized(addresses) ?? []).compactMap { Self.magicPacket(address: $0) }
        guard !packets.isEmpty else { return .noAddress }

        let socketFD = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard socketFD >= 0 else { return Self.refusal(errno) ? .broadcastNotPermitted : .failed }
        defer { Darwin.close(socketFD) }

        var enabled: Int32 = 1
        let optionResult = withUnsafePointer(to: &enabled) { pointer in
            Darwin.setsockopt(socketFD, SOL_SOCKET, SO_BROADCAST, pointer,
                socklen_t(MemoryLayout<Int32>.size))
        }
        guard optionResult == 0 else { return Self.refusal(errno) ? .broadcastNotPermitted : .failed }

        // Use only the primary Wi-Fi interface's IPv4 subnet plus limited
        // broadcast. Do not enumerate VPN/cellular/peer interfaces.
        var destinations = Set<UInt32>([UInt32.max])
        if let wifiBroadcast = Self.wifiBroadcast() { destinations.insert(wifiBroadcast) }
        var sent = false
        var denied = false
        // Wi-Fi loses such messages, and nothing answers them.
        for packet in packets + packets + packets {
            for address in destinations {
                guard !Task.isCancelled else { return .cancelled }
                var target = sockaddr_in()
                target.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                target.sin_family = sa_family_t(AF_INET)
                target.sin_port = in_port_t(9).bigEndian
                target.sin_addr.s_addr = address

                let result = packet.withUnsafeBytes { bytes in
                    withUnsafePointer(to: &target) { pointer in
                        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                            Darwin.sendto(socketFD, bytes.baseAddress, bytes.count, MSG_DONTWAIT,
                                $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                        }
                    }
                }
                if result == packet.count { sent = true }
                else if result < 0, Self.refusal(errno) { denied = true }
            }
        }
        if sent { return .sent }
        return denied ? .broadcastNotPermitted : .failed
    }

    private static func wifiBroadcast() -> UInt32? {
        var interfaces: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&interfaces) == 0, let first = interfaces else { return nil }
        defer { freeifaddrs(first) }
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let current = cursor {
            let item = current.pointee
            cursor = item.ifa_next
            guard String(cString: item.ifa_name) == "en0",
                  item.ifa_flags & UInt32(IFF_UP) != 0,
                  item.ifa_flags & UInt32(IFF_BROADCAST) != 0,
                  let address = item.ifa_addr, address.pointee.sa_family == sa_family_t(AF_INET),
                  let mask = item.ifa_netmask, mask.pointee.sa_family == sa_family_t(AF_INET) else { continue }
            let ip = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr }
            let netmask = mask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr }
            guard netmask != 0, netmask != UInt32.max else { continue }
            return ip | ~netmask
        }
        return nil
    }
}

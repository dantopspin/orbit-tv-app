import Foundation

// Newer Samsung TVs ignore the request for a list of installed apps, but still
// answer for one app at a time. So Orbit asks about the apps it knows. The
// approach and most IDs come from alvarengajr1/samsung-tv-mcp (MIT, see
// Docs/THIRD_PARTY.md).

enum SamsungAppCatalog {
    /// Some apps have a different ID by region or TV year.
    static let ids = [
        "3201907018807", "11101200001", // Netflix
        "111299001912", // YouTube
        "3201707014489", // YouTube TV
        "3201611010983", // YouTube Kids
        "3201910019365", "3201512006785", // Prime Video
        "3201901017640", "3202009021709", "3202204027038", // Disney+
        "3202301029760", // Max
        "3201807016597", // Apple TV
        "3201908019041", // Apple Music
        "3201606009684", // Spotify
        "3201608010191", // Deezer
        "3201710014874", // Amazon Music
        "3202203026841", // Twitch
        "3202008021577", // TikTok
        "3202302030097", // Crunchyroll
        "3201710014981", "3202110025305", // Paramount+
        "3201808016802", // Pluto TV
        "3201504001965", // Tubi
        "3201803015944", "3202006021105", // Discovery+
        "3201806016390", // DAZN
        "3201512006963", // Plex
        "3202203026799", // Xbox
        "3202102023078", // GeForce NOW
        "3201907018784", "3202010022079" // Internet
    ]
}

/// Finds and opens apps through the TV's local web service.
struct SamsungAppClient: Sendable {
    private enum Answer: Sendable {
        case installed(TVApp)
        case notInstalled
        case failed
    }

    /// Few enough at once that a slow TV can keep up.
    private static let batch = 6
    /// The TV has stopped answering, so asking about the rest is pointless.
    private static let failuresAllowed = 3

    let host: String
    let port: Int
    let session: URLSession

    /// The known apps this TV has, in the catalog's order.
    func installed() async throws -> [TVApp] {
        var found: [Int: TVApp] = [:]
        var failures = 0

        try await withThrowingTaskGroup(of: (Int, Answer).self) { group in
            var waiting = Array(SamsungAppCatalog.ids.enumerated())[...]
            func askNext() {
                guard let (index, id) = waiting.popFirst() else { return }
                group.addTask { (index, try await ask(about: id)) }
            }
            for _ in 0..<Self.batch { askNext() }

            while let (index, answer) = try await group.next() {
                switch answer {
                case .installed(let app): found[index] = app
                case .notInstalled: break
                case .failed: failures += 1
                }
                guard failures < Self.failuresAllowed else {
                    group.cancelAll()
                    throw TVControlError.unreachable
                }
                askNext()
            }
        }

        var names: Set<String> = []
        return found.sorted { $0.key < $1.key }.map(\.value).filter { names.insert($0.name).inserted }
    }

    func launch(id: String) async throws {
        // Saved favorites reach this too, so only known IDs go in the address.
        guard SamsungAppCatalog.ids.contains(id), let url = url(for: id) else {
            throw TVControlError.unsupported
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"

        let status: Int?
        do {
            let (_, response) = try await session.data(for: request, atMost: 65_536)
            status = (response as? HTTPURLResponse)?.statusCode
        } catch {
            try Self.rethrowCancellation(error)
            // The buttons use another connection, so this isn't a lost TV.
            throw TVControlError.rejected(status: nil, message:
                "Your Samsung TV didn’t confirm that the app opened. Check the TV, then try again.")
        }

        guard let status, (200..<300).contains(status) else {
            throw TVControlError.rejected(status: nil, message: status == 404
                ? "This app isn’t installed on your Samsung TV."
                : "Your Samsung TV didn’t open this app. Open it with the TV’s Home screen instead.")
        }
    }

    /// Whether the app is the one on screen.
    func isVisible(id: String) async -> Bool {
        guard let url = url(for: id),
              let (data, response) = try? await session.data(for: URLRequest(url: url), atMost: 65_536),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let app = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return app["visible"] as? Bool == true
    }

    private func ask(about id: String) async throws -> Answer {
        guard let url = url(for: id) else { return .notInstalled }
        do {
            let (data, response) = try await session.data(for: URLRequest(url: url), atMost: 65_536)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  let app = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let name = (app["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty else { return .notInstalled }
            return .installed(TVApp(id: id, name: String(name.prefix(60))))
        } catch {
            try Self.rethrowCancellation(error)
            return .failed
        }
    }

    private func url(for id: String) -> URL? {
        URL(string: "http://\(TVEndpointAddress.urlHost(host)):\(port)/api/v2/applications/\(id)")
    }

    private static func rethrowCancellation(_ error: Error) throws {
        if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
            throw CancellationError()
        }
    }
}

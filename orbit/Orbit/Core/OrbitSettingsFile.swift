import Foundation

/// The remote's look, and the names, rooms and favorites of saved TVs, as a
/// file for another iPhone.
///
/// It holds no address and no pairing key. A TV in it is only a description
/// that waits until Orbit has connected to that very TV, so a file can neither
/// add a TV nor make Orbit trust one, and the Free and Pro rules stay as they are.
struct OrbitSettingsFile: Codable, Equatable {
    struct TV: Codable, Equatable {
        /// The identity the TV proved, never where it was found.
        var id: String
        var platform: TVPlatform
        var name: String
        var room: String?
        var favorites: [RemoteFavorite]
    }

    enum Problem: Error, Equatable { case tooLarge, notReadable, newerVersion }

    static let currentVersion = 1
    static let largestSize = 256 * 1024
    static let mostTVs = 100
    static let mostFavorites = 200
    static let longestText = 200

    var version = currentVersion
    var remote: RemoteCustomizationPreferences
    var tvs: [TV]

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }

    /// Takes a file apart without trusting it. Nothing is changed by reading.
    static func read(_ data: Data) throws -> OrbitSettingsFile {
        guard data.count <= largestSize else { throw Problem.tooLarge }
        struct Head: Decodable { let version: Int }
        guard let head = try? JSONDecoder().decode(Head.self, from: data), head.version > 0 else { throw Problem.notReadable }
        guard head.version <= currentVersion else { throw Problem.newerVersion }
        guard var file = try? JSONDecoder().decode(Self.self, from: data),
              file.tvs.count <= mostTVs, file.tvs.allSatisfy(isAcceptable) else { throw Problem.notReadable }
        // The first description of a TV counts.
        var seen: Set<String> = []
        file.tvs = file.tvs.filter { seen.insert($0.id).inserted }
        return file
    }

    static func isAcceptable(_ tv: TV) -> Bool {
        let asDevice = TVDevice(id: tv.id, name: tv.name, platform: tv.platform, host: "")
        return TVReconnectIdentity.expectedID(for: asDevice) == tv.id && isAcceptable(tv.id) && isAcceptable(tv.name) &&
            (tv.room.map(isAcceptable) ?? true) && tv.favorites.count <= mostFavorites &&
            tv.favorites.allSatisfy { isAcceptable($0.targetID) && isAcceptable($0.name) }
    }

    private static func isAcceptable(_ text: String) -> Bool {
        !text.isEmpty && text.count <= longestText && !text.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    }
}

/// No screen offers this yet.
extension AppModel {
    private static let waitingKey = "orbit.importedTVs"

    /// Leaves out TVs that never proved which one they are.
    func settingsFile() -> OrbitSettingsFile {
        OrbitSettingsFile(remote: customization.preferences, tvs: deviceStore.devices.map { device in
            OrbitSettingsFile.TV(
                id: device.id, platform: device.platform, name: device.name, room: device.roomName,
                favorites: favorites.favorites(for: device.id, kind: .app) + favorites.favorites(for: device.id, kind: .input)
            )
        }.filter(OrbitSettingsFile.isAcceptable))
    }

    struct SettingsImport: Equatable {
        var completed = 0
        /// Described in the file, but not connected on this iPhone yet.
        var waiting = 0
        /// Whether this iPhone kept a remote that looks different.
        var keptOwnRemote = false
    }

    /// Fills in what is empty here. The remote's look is only replaced when
    /// it was never changed, or when the caller asked the user.
    @discardableResult
    func importSettings(_ file: OrbitSettingsFile, replacingRemote: Bool = false) -> SettingsImport {
        var result = SettingsImport()
        if customization.preferences != file.remote {
            if replacingRemote || customization.preferences == RemoteCustomizationPreferences() {
                customization.preferences = file.remote
            } else {
                result.keptOwnRemote = true
            }
        }
        var waiting = waitingTVs
        for tv in file.tvs {
            if hasConnectedBefore(tv.id), deviceStore.devices.contains(where: { $0.id == tv.id && $0.platform == tv.platform }) {
                complete(tv)
                result.completed += 1
            } else {
                waiting.removeAll { $0.id == tv.id }
                waiting.append(tv)
                result.waiting += 1
            }
        }
        waitingTVs = waiting.suffix(OrbitSettingsFile.mostTVs)
        return result
    }

    /// Called once a TV has proven its identity on this iPhone.
    func applyImportedSettings(to device: TVDevice, isNew: Bool) {
        // Nearly nobody has any, and this runs on every connection.
        guard UserDefaults.standard.object(forKey: Self.waitingKey) != nil,
              let tv = waitingTVs.first(where: { $0.id == device.id && $0.platform == device.platform }) else { return }
        waitingTVs.removeAll { $0.id == tv.id }
        if isNew, let saved = deviceStore.devices.first(where: { $0.id == tv.id }) { deviceStore.rename(saved, to: tv.name) }
        complete(tv)
    }

    private func complete(_ tv: OrbitSettingsFile.TV) {
        if let room = tv.room, deviceStore.devices.first(where: { $0.id == tv.id })?.roomName == nil {
            deviceStore.setRoomName(for: tv.id, to: room)
        }
        favorites.add(tv.favorites, for: tv.id)
    }

    private var waitingTVs: [OrbitSettingsFile.TV] {
        get {
            guard let data = UserDefaults.standard.data(forKey: Self.waitingKey) else { return [] }
            return (try? JSONDecoder().decode([OrbitSettingsFile.TV].self, from: data)) ?? []
        }
        set {
            UserDefaults.standard.set(newValue.isEmpty ? nil : try? JSONEncoder().encode(newValue), forKey: Self.waitingKey)
        }
    }
}

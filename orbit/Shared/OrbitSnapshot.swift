import Foundation

/// What the widgets and the Watch app show: the TV's name and its favorite
/// apps. Never an address or a pairing key; only the iPhone app talks to TVs.
struct OrbitSnapshot: Codable, Equatable, Sendable {
    struct App: Codable, Equatable, Identifiable, Sendable {
        let id: String
        let name: String
    }

    var tvID: String?
    var tvName: String?
    var isPro = false
    /// The favorite apps, in the order they were starred. Opening apps is Pro.
    var apps: [App] = []
    /// `RemoteCommand` raw values this TV has no button for. Optional, so a
    /// snapshot saved before this existed can still be read.
    var missingButtons: [String]?

    func has(_ button: String) -> Bool { missingButtons?.contains(button) != true }

    var favoriteApps: [App] { isPro ? apps : [] }
}

/// The small store the iPhone app shares with its widgets.
struct OrbitSharedStore {
    static let group = "group.com.dantopspin.orbitremote"
    /// How long a widget says that something went wrong.
    static let problemDuration: TimeInterval = 60

    struct Problem: Codable, Equatable {
        let text: String
        let date: Date
    }

    let defaults: UserDefaults?

    init(defaults: UserDefaults? = UserDefaults(suiteName: Self.group)) {
        self.defaults = defaults
    }

    var snapshot: OrbitSnapshot {
        get { read("snapshot") ?? OrbitSnapshot() }
        nonmutating set { write(newValue, "snapshot") }
    }

    var problem: Problem? {
        get { read("problem") }
        nonmutating set { write(newValue, "problem") }
    }

    private func read<Value: Decodable>(_ key: String) -> Value? {
        defaults?.data(forKey: key).flatMap { try? JSONDecoder().decode(Value.self, from: $0) }
    }

    private func write<Value: Encodable>(_ value: Value?, _ key: String) {
        defaults?.set(value.flatMap { try? JSONEncoder().encode($0) }, forKey: key)
    }
}

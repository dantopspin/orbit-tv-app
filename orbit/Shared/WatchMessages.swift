import Foundation

/// What the Watch asks the iPhone to do.
enum WatchRequest: Codable, Equatable {
    /// Send the current TV and apps.
    case refresh
    /// A `RemoteCommand` raw value.
    case press(String)
    case open(OrbitSnapshot.App, tvID: String)
}

struct WatchReply: Codable, Equatable {
    enum Problem: String, Codable {
        case noTV, noAnswer, other
    }

    var snapshot: OrbitSnapshot
    var problem: Problem?
    /// Why, in words, when the problem is `other`.
    var message: String?
}

enum WatchWire {
    static let snapshotKey = "snapshot"

    static func encode<Value: Encodable>(_ value: Value) -> Data {
        (try? JSONEncoder().encode(value)) ?? Data()
    }

    static func decode<Value: Decodable>(_ type: Value.Type, from data: Data) -> Value? {
        try? JSONDecoder().decode(type, from: data)
    }
}

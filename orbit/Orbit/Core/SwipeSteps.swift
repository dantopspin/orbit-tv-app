import CoreGraphics
import Foundation

/// Turns a moving finger into arrow presses: the first after a short move,
/// then one for each further stretch while the finger keeps going.
///
/// Nothing is saved up. A finger that outruns the TV skips steps, and lifting
/// it ends the movement at once.
struct SwipeSteps {
    static let firstStep: CGFloat = 18
    static let nextStep: CGFloat = 32
    static let shortestGap: TimeInterval = 0.09
    /// How much further the other way a finger must go to change direction
    /// between up/down and left/right, so a slanted swipe doesn't zigzag.
    private static let turn: CGFloat = 1.5

    private var origin: CGSize = .zero
    private var lastStep: Date?
    private var isHorizontal: Bool?

    /// The press this movement is worth, if any. `isRepeat` marks every step
    /// after the first.
    mutating func move(to position: CGSize, at time: Date) -> (command: RemoteCommand, isRepeat: Bool)? {
        let dx = position.width - origin.width
        let dy = position.height - origin.height
        let horizontal = switch isHorizontal {
        case true?: abs(dy) <= abs(dx) * Self.turn
        case false?: abs(dx) > abs(dy) * Self.turn
        case nil: abs(dx) > abs(dy)
        }

        let distance = horizontal ? dx : dy
        guard abs(distance) >= (lastStep == nil ? Self.firstStep : Self.nextStep) else { return nil }
        if let lastStep, time.timeIntervalSince(lastStep) < Self.shortestGap { return nil }

        let isRepeat = lastStep != nil
        origin = position
        lastStep = time
        isHorizontal = horizontal
        if horizontal { return (distance > 0 ? .right : .left, isRepeat) }
        return (distance > 0 ? .down : .up, isRepeat)
    }
}

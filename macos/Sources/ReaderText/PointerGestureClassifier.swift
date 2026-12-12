import CoreGraphics
import Foundation

/// Pure click-versus-drag classifier matching `ReaderView` interaction semantics:
/// an unmodified single left-click that stays within `dragThreshold` and ends with
/// no selected text activates sentence playback; any drag or selection suppresses activation.
public struct PointerClickDragClassifier: Hashable, Sendable {
    public static let defaultDragThreshold: CGFloat = 4.0

    public let dragThreshold: CGFloat
    public private(set) var origin: CGPoint?
    public private(set) var exceededThreshold: Bool = false

    public init(dragThreshold: CGFloat = PointerClickDragClassifier.defaultDragThreshold) {
        self.dragThreshold = max(1.0, dragThreshold)
    }

    public mutating func beginPress(
        at point: CGPoint,
        isPrimaryButton: Bool,
        clickCount: Int,
        hasModifierKeys: Bool
    ) {
        reset()
        guard isPrimaryButton, clickCount == 1, !hasModifierKeys else {
            return
        }
        origin = point
        exceededThreshold = false
    }

    public mutating func recordDrag(to point: CGPoint) {
        guard let origin else { return }
        if Self.manhattanDistance(from: origin, to: point) >= dragThreshold {
            exceededThreshold = true
            self.origin = nil
        }
    }

    /// Evaluates mouse release and returns `true` only when the gesture qualifies as a sentence click.
    public mutating func endPress(
        at point: CGPoint,
        isPrimaryButton: Bool,
        hasTextSelection: Bool
    ) -> Bool {
        defer { reset() }
        guard isPrimaryButton, !exceededThreshold, let origin else {
            return false
        }
        guard Self.manhattanDistance(from: origin, to: point) < dragThreshold else {
            return false
        }
        return !hasTextSelection
    }

    public mutating func reset() {
        origin = nil
        exceededThreshold = false
    }

    public static func manhattanDistance(from start: CGPoint, to end: CGPoint) -> CGFloat {
        abs(end.x - start.x) + abs(end.y - start.y)
    }
}

import CoreGraphics
import Foundation

/// An app a chat brought to the front, until it gives the front back or the person goes elsewhere.
public struct ComputerFrontHold: Sendable {
    // MARK: - Types

    public enum Place: Sendable, Equatable {
        case front, behind
        /// It was in front, and the person left it.
        case lost
    }

    // MARK: - Variables

    public let pid: pid_t
    /// The app to give the front back to.
    public let previous: pid_t?
    public let pointer: CGPoint?
    /// Where the last click left the pointer.
    public var clicked: CGPoint?
    private var wasInFront = false

    // MARK: - Initializers

    public init(pid: pid_t, previous: pid_t?, pointer: CGPoint?) {
        (self.pid, self.previous, self.pointer) = (pid, previous, pointer)
    }

    // MARK: - Actions

    /// Where the app is, now that `front` is the one in front.
    public mutating func place(front: pid_t?) -> Place {
        if front == pid { wasInFront = true }
        return front == pid ? .front : wasInFront ? .lost : .behind
    }

    /// Where to put the pointer back, unless the person moved it since.
    public func pointerToRestore(from now: CGPoint?) -> CGPoint? {
        guard let clicked, let now, hypot(now.x - clicked.x, now.y - clicked.y) <= 8 else { return nil }
        return pointer
    }
}

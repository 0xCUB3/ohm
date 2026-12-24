import CoreGraphics
import Foundation

/// A screen rectangle in points, from the top left of the main display, as clicks take it.
public struct ComputerBounds: Codable, Sendable, Hashable {
    // MARK: - Variables

    public let x, y, width, height: Int

    // MARK: - Initializers

    public init(_ rect: CGRect) {
        x = Int(rect.minX.rounded())
        y = Int(rect.minY.rounded())
        width = Int(rect.width.rounded())
        height = Int(rect.height.rounded())
    }
}

/// One control of a `ComputerTree`.
public struct ComputerNode: Codable, Sendable, Hashable {
    // MARK: - Variables

    public let ref: String
    public let depth: Int
    public let role: String
    public let name: String?
    public let value: String?
    /// Only given when false.
    public let enabled: Bool?
    /// Only given when true.
    public let focused: Bool?
    /// A password field, whose value is never read.
    public let secure: Bool?
    public let bounds: ComputerBounds?
    /// How many more rows it holds than are in view. Only given when there are some.
    public var hiddenRows: Int?
}

/// The controls an app shows, in reading order.
public struct ComputerTree: Codable, Sendable, Equatable {
    // MARK: - Variables

    public var app: String
    public var pid: Int32
    public var nodes: [ComputerNode]
    public var truncated: Bool
    public var refsExpireInSeconds: Int

    public var hasWindow: Bool { nodes.contains { $0.role == "AXWindow" } }
}

/// What an action did, and how.
public struct ComputerOutcome: Codable, Sendable, Equatable {
    // MARK: - Types

    /// How an action reached the app, from the least to the most noticeable.
    public enum Method: String, Codable, Sendable, Comparable, CaseIterable {
        /// Through the control itself, which moves nothing.
        case accessibility
        case menu
        /// Keys sent to the app's process, which stays where it is.
        case keys
        /// The pointer's events sent to the app's process, while the pointer stays where it is.
        case events
        /// The app came to the front.
        case front

        public static func < (one: Self, other: Self) -> Bool {
            allCases.firstIndex(of: one)! < allCases.firstIndex(of: other)!
        }
    }

    // MARK: - Variables

    /// False when nothing shows that it happened.
    public var ok = true
    public let method: Method
    /// Only given when the app doesn't show that the action happened.
    public var note: String?

    // MARK: - Initializers

    public init(method: Method, note: String? = nil) {
        self.method = method
        self.note = note
    }
}

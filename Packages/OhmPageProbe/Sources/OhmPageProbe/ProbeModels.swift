import CoreGraphics
import Foundation

/// Stable reference to a live DOM element captured inside an isolated probe world.
public struct PageRef: Sendable, Codable, Equatable {
    /// Frames of other sites number theirs from here on, each with as many to itself.
    public static let otherSiteFrames = 100

    /// Whether it is in a frame of another site than the page's own.
    public var isInOtherSite: Bool { frameID >= Self.otherSiteFrames }

    public let raw: String
    public let generation: Int
    public let frameID: Int
    public let elementIndex: Int
    public let role: String
    public let name: String
    public let tag: String
    public let rect: CGRect
    public let fingerprint: String
    public let origin: String
    public let isSensitive: Bool
    public let isEditable: Bool
    public let isSubmitLike: Bool
    public let href: String?
    public let value: String?
    public let actions: [String]

    public init(
        raw: String,
        generation: Int,
        frameID: Int,
        elementIndex: Int,
        role: String,
        name: String,
        tag: String,
        rect: CGRect,
        fingerprint: String,
        origin: String,
        isSensitive: Bool,
        isEditable: Bool,
        isSubmitLike: Bool,
        href: String? = nil,
        value: String? = nil,
        actions: [String] = []
    ) {
        self.raw = raw
        self.generation = generation
        self.frameID = frameID
        self.elementIndex = elementIndex
        self.role = role
        self.name = name
        self.tag = tag
        self.rect = rect
        self.fingerprint = fingerprint
        self.origin = origin
        self.isSensitive = isSensitive
        self.isEditable = isEditable
        self.isSubmitLike = isSubmitLike
        self.href = href
        self.value = value
        self.actions = actions
    }
}

/// Overlay badge descriptor for `annotatedScreenshot` rendering over a captured page image.
public struct AnnotatedOverlayDescriptor: Sendable, Codable, Equatable {
    public let ref: String
    public let shortRef: String
    public let label: String
    public let role: String
    public let rect: CGRect
    public let isSensitive: Bool

    public init(
        ref: String,
        shortRef: String,
        label: String,
        role: String,
        rect: CGRect,
        isSensitive: Bool
    ) {
        self.ref = ref
        self.shortRef = shortRef
        self.label = label
        self.role = role
        self.rect = rect
        self.isSensitive = isSensitive
    }
}

/// Compact Aside-style accessibility/DOM snapshot with line-level diff and live element refs.
public struct PageSnapshot: Sendable, Codable, Equatable {
    public let generation: Int
    public let url: String
    public let title: String
    public let origin: String
    public let tree: String
    public let diff: String
    public let refs: [PageRef]
    public let truncated: Bool

    public init(
        generation: Int,
        url: String,
        title: String,
        origin: String,
        tree: String,
        diff: String,
        refs: [PageRef],
        truncated: Bool
    ) {
        self.generation = generation
        self.url = url
        self.title = title
        self.origin = origin
        self.tree = tree
        self.diff = diff
        self.refs = refs
        self.truncated = truncated
    }

    // MARK: - Actions - Outline

    /// Compare the complete outline, including cross-origin frames, with the last successful capture.
    public func comparing(to baseline: String?, frames: [(origin: String, part: PageSnapshot)] = []) -> PageSnapshot {
        var tree = self.tree
        var refs = self.refs
        for (origin, part) in frames where !part.tree.isEmpty {
            tree += "\n# frame from \(origin)\n\(part.tree)"
            refs += part.refs
        }
        return PageSnapshot(
            generation: generation, url: url, title: title, origin: origin, tree: tree,
            diff: ProbeScript.computeLineDiff(previous: baseline, current: tree), refs: refs, truncated: truncated)
    }

    /// Overlay box/badge descriptors for non-empty interactive elements in the current viewport.
    public var annotatedOverlays: [AnnotatedOverlayDescriptor] {
        refs.compactMap { ref in
            guard ref.rect.width > 0, ref.rect.height > 0 else { return nil }
            let shortRef = ref.frameID > 0 ? "f\(ref.frameID)e\(ref.elementIndex)" : "e\(ref.elementIndex)"
            let label = ref.name.isEmpty ? ref.role : ref.name
            return AnnotatedOverlayDescriptor(
                ref: ref.raw,
                shortRef: shortRef,
                label: label,
                role: ref.role,
                rect: ref.rect,
                isSensitive: ref.isSensitive
            )
        }
    }
}

/// Supported actions executed on a validated `PageRef`.
public enum PageActionKind: Sendable, Equatable, Codable {
    case click
    case doubleClick
    case rightClick
    /// Takes the element to a point of the viewport, or to the middle of another ref.
    case drag(to: CGPoint?, toRef: String?)
    case type(text: String, clearFirst: Bool)
    case select(value: String)
    case scroll(deltaX: Double, deltaY: Double)
    case focus
    case hover
    /// Gives a file field the files handed over before it.
    case upload
    /// Space-separated key names, each optionally with modifiers (`Enter`, `ArrowRight ArrowRight`, `Shift+Tab`).
    case press(keys: String)

    public var isPress: Bool { if case .press = self { true } else { false } }
}

/// Outcome of executing a `PageActionKind` against a live `PageRef`.
public struct PageActionResult: Sendable, Equatable, Codable {
    public let succeeded: Bool
    public let error: String?
    public let rect: CGRect?
    public let navigatedURL: String?
    /// Which of the page's code editors it is, by `PageEditors`, when its model is to be asked to take the text.
    public let editor: Int?
    /// Active input kind after `prepareOnly` focus, avoiding an extra IPC round trip for native typing.
    public let focusedField: String?

    public init(
        succeeded: Bool,
        error: String? = nil,
        rect: CGRect? = nil,
        navigatedURL: String? = nil,
        editor: Int? = nil,
        focusedField: String? = nil
    ) {
        self.succeeded = succeeded
        self.error = error
        self.rect = rect
        self.navigatedURL = navigatedURL
        self.editor = editor
        self.focusedField = focusedField
    }
}

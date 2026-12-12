import CoreGraphics
import Foundation

/// Stable reference to a live DOM element captured inside an isolated probe world.
public struct PageRef: Sendable, Codable, Equatable {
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

/// Read-only description of an interstitial bot challenge detected on the page.
public struct ChallengeDescriptor: Sendable, Codable, Equatable {
    /// `recaptcha`, `turnstile`, `hcaptcha`, `tencent`, or `image_text`.
    public let kind: String
    /// Snapshot ref of the widget when the probe map already knows the element, else nil.
    public let ref: String?
    /// Widget bounds in viewport CSS pixels, ready for a coordinate click or OCR crop.
    public let rect: CGRect?

    public init(kind: String, ref: String? = nil, rect: CGRect? = nil) {
        self.kind = kind
        self.ref = ref
        self.rect = rect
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

/// Result of hit-testing a viewport point for Inspector / Pick Element / modified-click routing.
public struct ElementPickResult: Sendable, Codable, Equatable {
    public let ref: PageRef
    public let computedStyles: [String: String]
    public let cssSelector: String
    public let textPreview: String
    public let frameworkHint: String?
    public let isSensitive: Bool

    public init(
        ref: PageRef,
        computedStyles: [String: String],
        cssSelector: String,
        textPreview: String,
        frameworkHint: String? = nil,
        isSensitive: Bool
    ) {
        self.ref = ref
        self.computedStyles = computedStyles
        self.cssSelector = cssSelector
        self.textPreview = textPreview
        self.frameworkHint = frameworkHint
        self.isSensitive = isSensitive
    }
}

/// Supported actions executed on a validated `PageRef`.
public enum PageActionKind: Sendable, Equatable, Codable {
    case click
    case type(text: String, clearFirst: Bool)
    case select(value: String)
    case scroll(deltaX: Double, deltaY: Double)
    case focus
    case hover
    case upload(fileName: String, content: String, mimeType: String)
    /// Space-separated key names, each optionally with modifiers (`Enter`, `ArrowRight ArrowRight`, `Shift+Tab`).
    case press(keys: String)
}

/// Outcome of executing a `PageActionKind` against a live `PageRef`.
public struct PageActionResult: Sendable, Equatable, Codable {
    public let succeeded: Bool
    public let error: String?
    public let rect: CGRect?
    public let navigatedURL: String?

    public init(
        succeeded: Bool,
        error: String? = nil,
        rect: CGRect? = nil,
        navigatedURL: String? = nil
    ) {
        self.succeeded = succeeded
        self.error = error
        self.rect = rect
        self.navigatedURL = navigatedURL
    }
}

/// Descriptor for a WebMCP tool discovered via `navigator.modelContext`,
/// `<script type="application/webmcp+json">`, or declarative `<form toolname="...">`.
public struct WebMCPToolDescriptor: Sendable, Codable, Equatable {
    public let name: String
    public let description: String
    public let inputSchemaJSON: String
    public let source: String
    public let readOnlyHint: Bool

    public init(
        name: String,
        description: String,
        inputSchemaJSON: String = #"{"type":"object","properties":{}}"#,
        source: String,
        readOnlyHint: Bool = false
    ) {
        self.name = name
        self.description = description
        self.inputSchemaJSON = inputSchemaJSON
        self.source = source
        self.readOnlyHint = readOnlyHint
    }
}

/// Outcome of invoking a WebMCP tool or declarative `form[toolname]` in the page context.
public struct WebMCPCallResult: Sendable, Codable, Equatable {
    public let succeeded: Bool
    public let outputJSON: String
    public let error: String?

    public init(
        succeeded: Bool,
        outputJSON: String = "null",
        error: String? = nil
    ) {
        self.succeeded = succeeded
        self.outputJSON = outputJSON
        self.error = error
    }
}

/// Result of matching a citation quote against extracted document paragraphs.
public struct QuoteCitationMatch: Sendable, Equatable, Codable {
    public let paragraphIndex: Int
    public let matchedText: String
    public let score: Double

    public init(paragraphIndex: Int, matchedText: String, score: Double) {
        self.paragraphIndex = paragraphIndex
        self.matchedText = matchedText
        self.score = score
    }
}

/// Quote-anchored citation matcher that survives DOM reflow and tab hibernation.
public enum QuoteCitationMatcher {
    public static func normalize(_ text: String) -> String {
        text.components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .lowercased()
    }

    public static func bestMatch(quote: String, in paragraphs: [String]) -> QuoteCitationMatch? {
        let normalizedQuote = normalize(quote)
        guard !normalizedQuote.isEmpty else { return nil }

        // 1. Exact or substring match on normalized text.
        for (index, paragraph) in paragraphs.enumerated() {
            let normParagraph = normalize(paragraph)
            if normParagraph == normalizedQuote {
                return QuoteCitationMatch(paragraphIndex: index, matchedText: paragraph, score: 1.0)
            }
            if normParagraph.contains(normalizedQuote) {
                return QuoteCitationMatch(paragraphIndex: index, matchedText: paragraph, score: 0.95)
            }
        }

        // 2. Token overlap fallback for minor punctuation/reflow edits.
        let quoteTokens = Set(normalizedQuote.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
        guard !quoteTokens.isEmpty else { return nil }

        var best: QuoteCitationMatch?
        for (index, paragraph) in paragraphs.enumerated() {
            let pTokens = Set(normalize(paragraph).split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
            guard !pTokens.isEmpty else { continue }
            let intersection = quoteTokens.intersection(pTokens).count
            let score = Double(intersection) / Double(quoteTokens.count)
            if score >= 0.6, score > (best?.score ?? 0) {
                best = QuoteCitationMatch(paragraphIndex: index, matchedText: paragraph, score: score)
            }
        }
        return best
    }
}

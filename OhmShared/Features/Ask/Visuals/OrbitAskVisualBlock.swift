import CryptoKit
import Foundation

/// One visual in a reply, finished or still arriving.
struct OrbitAskVisualBlock: Hashable, Sendable {
    // MARK: - Static Variables

    private static let heights: ClosedRange<CGFloat> = 60...1_600

    // MARK: - Variables

    let kind: OrbitAskVisualKind
    let source: String
    /// Whether the fence closed, so `source` is all there is.
    let isComplete: Bool
    /// The title the fence or the visual gives, when it has one.
    let title: String?
    /// The height the fence promised, so the finished visual lands where its placeholder was.
    let promisedHeight: CGFloat?

    var displayTitle: String { title ?? kind.title }
    /// The room the visual gets until its own height is known.
    var reservedHeight: CGFloat { promisedHeight ?? kind.buildingHeight }

    var drawsDiagram: Bool {
        kind == .mermaid || (kind == .html && (source.contains("mermaid") || source.contains("data-diagram")))
    }
    var needsPreflight: Bool {
        kind == .html && (source.contains("text/ohm") || source.contains("text/glsl") || source.contains("data-steps"))
    }
    var drawsMap: Bool { source.contains("data-map") }

    /// Names what this block draws, the same in every place that shows it.
    var key: String {
        let digest = SHA256.hash(data: Data((kind.name + "\n" + source).utf8))
        return digest.prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Initializers

    /// `attributes` is what follows the language in the fence: `title="…" height=320`.
    init(kind: OrbitAskVisualKind, source: String, isComplete: Bool, attributes: String = "") {
        self.kind = kind
        self.source = source
        self.isComplete = isComplete
        let named = attributes.firstMatch(of: /title\s*=\s*(?:"([^"]*)"|'([^']*)')/)
        let spelled = (named?.1 ?? named?.2).map { $0.trimmingCharacters(in: .whitespaces) }
        title = spelled.flatMap { $0.isEmpty ? nil : String($0.prefix(120)) } ?? kind.title(in: source)
        promisedHeight = attributes.firstMatch(of: /height\s*=\s*"?(\d{2,4})/)
            .flatMap { Double($0.1) }
            .map { min(max(CGFloat($0), Self.heights.lowerBound), Self.heights.upperBound) }
    }
}

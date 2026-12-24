import Foundation

/// What a reply's fenced block draws, by the language its fence names.
struct OrbitAskVisualKind: Hashable, Sendable {
    // MARK: - Static Variables

    /// JSON for a native Swift Charts chart.
    static let chart = OrbitAskVisualKind(
        name: "ohm-chart", title: String(localized: "Chart"), buildingHeight: 264, sketch: .bars,
        titlePattern: #""title"\s*:\s*"((?:[^"\\]|\\.)*)""#)
    /// HTML, CSS and SVG with Ohm's own controls.
    static let html = OrbitAskVisualKind(
        name: "ohm-visual", title: String(localized: "Visual"), buildingHeight: 280, sketch: .lines,
        titlePattern: #"<(?:title|h[1-3])[^>]*>\s*([^<]+?)\s*</"#)
    static let svg = OrbitAskVisualKind(
        name: "svg", title: String(localized: "Drawing"), buildingHeight: 220, sketch: .lines,
        titlePattern: #"<title[^>]*>\s*([^<]+?)\s*</"#)
    static let mermaid = OrbitAskVisualKind(
        name: "mermaid", title: String(localized: "Diagram"), buildingHeight: 240, sketch: .lines,
        titlePattern: #"(?m)^\s*(?:pie\s+)?title:?\s+(.+)$"#)

    static let all: [OrbitAskVisualKind] = [chart, html, svg, mermaid]

    // MARK: - Types

    /// The shape a visual is hinted at with while it is built.
    enum Sketch: Hashable, Sendable {
        case bars
        case lines
    }

    // MARK: - Variables

    /// The language the fence names.
    let name: String
    /// What the visual is called when it has no title.
    let title: String
    /// The room it gets while it is built when its fence promises none.
    let buildingHeight: CGFloat
    let sketch: Sketch
    private let titlePattern: String

    // MARK: - Actions

    static func named(_ name: String) -> OrbitAskVisualKind? {
        all.first { $0.name == name }
    }

    /// The title `source` gives itself, as soon as that much of it has arrived.
    func title(in source: String) -> String? {
        // A title comes first, so a long visual is never searched through.
        let head = String(source.prefix(2_000))
        guard let expression = try? NSRegularExpression(pattern: titlePattern, options: .caseInsensitive),
            let match = expression.firstMatch(in: head, range: NSRange(head.startIndex..., in: head)),
            let range = Range(match.range(at: 1), in: head)
        else { return nil }
        let title = head[range].trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? nil : title
    }
}

import SwiftUI

/// Rows with lines between them, as wide as the reply. Cells wrap, a table with many columns scrolls, and it is copied
/// as a table wherever it goes.
struct OrbitAskTableView: View {
    // MARK: - Static Variables

    private static let minimumColumnWidth: CGFloat = 84

    // MARK: - Variables

    let headers: [String]
    let alignments: [BrowserAskMathParser.TableAlignment]
    let rows: [[String]]
    let metrics: OrbitAskTextMetrics

    @Environment(\.colorScheme) private var colorScheme
    @State private var width: CGFloat = 0
    @State private var isHovered = false

    // MARK: - Body

    var body: some View {
        ScrollView(.horizontal) { grid(width: width) }
            .defaultScrollAnchor(.leading)
            .scrollIndicators(.automatic)
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = $0 }
            .overlay(alignment: .topTrailing) {
                #if os(macOS)
                    copyMenu.opacity(isHovered ? 1 : 0).animation(.easeOut(duration: 0.14), value: isHovered)
                #endif
            }
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
            .contextMenu { copies }
    }

    // MARK: - Actions - Subviews

    private func grid(width: CGFloat) -> some View {
        Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
            GridRow {
                ForEach(Array(headers.enumerated()), id: \.offset) { column, header in
                    cell(header, in: column, font: metrics.font.weight(.semibold))
                }
            }
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                Rectangle()
                    .fill(.separator)
                    .frame(height: 0.5)
                    .gridCellUnsizedAxes(.horizontal)
                GridRow {
                    ForEach(Array(row.enumerated()), id: \.offset) { column, text in
                        cell(text, in: column, font: metrics.font)
                    }
                }
            }
        }
        .lineSpacing(metrics.lineSpacing)
        .textSelection(.enabled)
        .frame(width: max(width, CGFloat(headers.count) * Self.minimumColumnWidth), alignment: .leading)
    }

    private func cell(_ text: String, in column: Int, font: Font) -> some View {
        let alignment = column < alignments.count ? alignments[column] : .leading
        return BrowserAskRichParagraph(text: text, font: font, mathFontSize: metrics.mathSize)
            .multilineTextAlignment(alignment.textAlignment)
            .padding(.vertical, 7)
            .padding(.leading, column == 0 ? 0 : 12)
            .padding(.trailing, column == headers.count - 1 ? 0 : 12)
            // The last column takes what the others leave.
            .frame(
                maxWidth: column == headers.count - 1 ? .infinity : nil,
                alignment: Alignment(horizontal: alignment.horizontalAlignment, vertical: .top)
            )
            .gridColumnAlignment(alignment.horizontalAlignment)
    }

    #if os(macOS)
        private var copyMenu: some View {
            Menu("Copy Table", systemImage: "doc.on.doc") { copies }
                .labelStyle(.iconOnly)
                .menuStyle(.button)
                .menuIndicator(.hidden)
                .buttonStyle(.borderless)
                .controlSize(.small)
                .padding(.horizontal, 5)
                .padding(.vertical, 3)
                .orbitGlassSurface(in: Capsule(), interactive: true)
                .fixedSize()
                .help("Copy Table")
        }
    #endif

    private var copies: some View {
        Group {
            Button("Copy Table", systemImage: "tablecells") {
                OrbitAskMarkdownView.copyRich(html: html, text: separated(by: "\t") { $0 })
            }
            Button("Copy as Markdown", systemImage: "text.alignleft") { OrbitAskMarkdownView.copyString(markdown) }
            Button("Copy as CSV", systemImage: "list.bullet.rectangle") { OrbitAskMarkdownView.copyString(csv) }
            Button("Copy as Image", systemImage: "photo") { copyImage() }
        }
        .labelStyle(.titleAndIcon)
    }

    // MARK: - Actions - Copying

    private var csv: String {
        separated(by: ",") { cell in
            guard cell.contains(where: { $0 == "," || $0 == "\"" || $0.isNewline }) else { return cell }
            return "\"" + cell.replacing("\"", with: "\"\"") + "\""
        }
    }

    private var markdown: String {
        func line(_ cells: [String]) -> String {
            "| " + cells.map { $0.replacing("|", with: "\\|") }.joined(separator: " | ") + " |"
        }
        let marks = headers.indices.map { column -> String in
            switch column < alignments.count ? alignments[column] : .leading {
            case .leading: "---"
            case .center: ":---:"
            case .trailing: "---:"
            }
        }
        return ([line(headers), line(marks)] + rows.map(line)).joined(separator: "\n")
    }

    private var html: String {
        func row(_ cells: [String], _ tag: String) -> String {
            let escaped = cells.map {
                Self.words($0).replacing("&", with: "&amp;").replacing("<", with: "&lt;").replacing(">", with: "&gt;")
            }
            return "<tr>" + escaped.map { "<\(tag)>\($0)</\(tag)>" }.joined() + "</tr>"
        }
        return "<meta charset=\"utf-8\"><table>" + row(headers, "th") + rows.map { row($0, "td") }.joined() + "</table>"
    }

    private func separated(by mark: String, _ quote: (String) -> String) -> String {
        ([headers] + rows).map { $0.map { quote(Self.words($0)) }.joined(separator: mark) }.joined(separator: "\n")
    }

    /// A cell without its Markdown.
    private static func words(_ cell: String) -> String {
        String(BrowserAskRichParagraph.inlineMarkdown(cell).characters)
    }

    private func copyImage() {
        let look = OrbitAskVisualTheme(
            colorScheme: colorScheme, environment: EnvironmentValues(), fontSize: metrics.size)
        let picture = grid(width: max(width, 320)).padding(20).background(look.ground)
        let renderer = ImageRenderer(content: picture.environment(\.colorScheme, colorScheme))
        renderer.scale = 2
        if let png = renderer.cgImage?.ohmPNG { OrbitAskMarkdownView.copyImage(png) }
    }
}

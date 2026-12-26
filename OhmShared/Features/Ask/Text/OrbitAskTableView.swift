import SwiftUI

/// Rows with lines between them, as wide as the reply. Cells wrap, a table with more columns than fit scrolls, and it is
/// copied as a table wherever it goes.
struct OrbitAskTableView: View {
    // MARK: - Static Variables

    private static let minimumColumnWidth: CGFloat = 84

    // MARK: - Variables

    let headers: [String]
    let alignments: [BrowserAskMathParser.TableAlignment]
    let rows: [[String]]
    let metrics: OrbitAskTextMetrics

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.orbitAskFound) private var found
    @Environment(\.orbitAskLinks) private var links
    @State private var width: CGFloat = 0
    @State private var isHovered = false

    private var prose: OrbitAskProse { OrbitAskProse(metrics: metrics, colorScheme: colorScheme, links: links) }

    // MARK: - Body

    var body: some View {
        let minimumWidth = CGFloat(headers.count) * Self.minimumColumnWidth
        ViewThatFits(in: .horizontal) {
            // Many short columns may fit all the same.
            if minimumWidth > width { grid().frame(maxWidth: .infinity, alignment: .leading) }
            ScrollView(.horizontal) { grid(width: max(width, minimumWidth)) }
                .defaultScrollAnchor(.leading)
                .scrollIndicators(.automatic)
                .scrollIndicatorsFlash(onAppear: minimumWidth > width)
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        }
        .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = $0 }
        .overlay(alignment: .topTrailing) {
            #if os(macOS)
                copyMenu.opacity(isHovered ? 1 : 0).animation(OhmMotion.hoverFade, value: isHovered)
            #endif
        }
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .contextMenu { copies }
        .environment(
            \.orbitAskTextActions,
            [
                OrbitAskTextAction(title: String(localized: "Copy Table"), symbol: "tablecells", perform: copyTable)
            ])
    }

    // MARK: - Actions - Subviews

    private func grid(width: CGFloat? = nil, isPicture: Bool = false) -> some View {
        Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
            GridRow {
                ForEach(Array(headers.enumerated()), id: \.offset) { column, header in
                    cell(header, at: (0, column), isPicture)
                }
            }
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                Rectangle()
                    .fill(.separator)
                    .frame(height: 0.5)
                    .gridCellUnsizedAxes(.horizontal)
                GridRow {
                    ForEach(Array(row.enumerated()), id: \.offset) { column, text in
                        cell(text, at: (index + 1, column), isPicture)
                    }
                }
            }
        }
        .frame(width: width, alignment: .leading)
    }

    private func cell(
        _ text: String, at place: (row: Int, column: Int), _ isPicture: Bool
    ) -> some View {
        let column = place.column
        let alignment = column < alignments.count ? alignments[column] : .leading
        return Group {
            if isPicture {
                richCell(text, row: place.row, alignment: alignment)
            } else if let pictures = BrowserAskMathParser.pictures(in: text) {
                // Its row and column say what it is of.
                OrbitAskPicturesView(pictures: pictures, isInTable: true).frame(minWidth: 140)
            } else if found.words.isEmpty {
                richCell(text, row: place.row, alignment: alignment).textSelection(.enabled)
            } else {
                OrbitAskText(
                    parts: [prose.cell(text, isHeader: place.row == 0, alignment: alignment.nsAlignment)], shape: .hug,
                    found: found.current == nil ? found : found.after(places(before: place)),
                    icons: links?.sites.icons ?? [:]
                )
            }
        }
        .padding(.vertical, 7)
        .padding(.leading, column == 0 ? 0 : 12)
        .padding(.trailing, column == headers.count - 1 ? 0 : 12)
        // The last column takes what the others leave.
        .frame(
            maxWidth: column == headers.count - 1 || hasPictures(column) ? .infinity : nil,
            alignment: Alignment(horizontal: alignment.horizontalAlignment, vertical: .top)
        )
        .gridColumnAlignment(alignment.horizontalAlignment)
    }

    private func richCell(_ text: String, row: Int, alignment: BrowserAskMathParser.TableAlignment) -> some View {
        BrowserAskRichParagraph(
            text: text, font: metrics.font.weight(row == 0 ? .semibold : .regular),
            mathFontSize: metrics.mathSize
        )
        .lineSpacing(metrics.lineSpacing)
        .multilineTextAlignment(alignment.textAlignment)
    }

    /// Columns with pictures share the room.
    private func hasPictures(_ column: Int) -> Bool {
        rows.contains { column < $0.count && BrowserAskMathParser.pictures(in: $0[column]) != nil }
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
            Button("Copy Table", systemImage: "tablecells", action: copyTable)
            Button("Copy as Markdown", systemImage: "text.alignleft") { OrbitAskMarkdownView.copyString(markdown) }
            Button("Copy as CSV", systemImage: "list.bullet.rectangle") { OrbitAskMarkdownView.copyString(csv) }
            Button("Copy as Image", systemImage: "photo") { copyImage() }
        }
        .labelStyle(.titleAndIcon)
    }

    /// How many places Find in Chat has in the cells before `place`.
    private func places(before place: (row: Int, column: Int)) -> Int {
        ([headers] + rows).flatMap(\.self).prefix(place.row * headers.count + place.column).reduce(0) {
            $0
                + OrbitAskTextView.places(
                    of: found.words, in: prose.cell($1, isHeader: false, alignment: .natural).string
                ).count
        }
    }

    // MARK: - Actions - Copying

    private func copyTable() { OrbitAskMarkdownView.copyRich(html: html, text: separated(by: "\t") { $0 }) }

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
        let pictureWidth = max(width, 320, CGFloat(headers.count) * Self.minimumColumnWidth)
        let picture = grid(width: pictureWidth, isPicture: true).padding(20).background(look.ground)
        let renderer = ImageRenderer(content: picture.environment(\.colorScheme, colorScheme))
        renderer.scale = 2
        if let png = renderer.cgImage?.ohmPNG { OrbitAskMarkdownView.copyImage(png) }
    }
}

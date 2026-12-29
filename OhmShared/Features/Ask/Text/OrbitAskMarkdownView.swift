import OhmCore
import SwiftUI
import UniformTypeIdentifiers

/// A reply, or part of one, as it is meant to be read: prose set as one text, and code, tables, equations, pictures and
/// visuals between.
struct OrbitAskMarkdownView: View, Equatable {
    // MARK: - Variables

    let text: String
    var fontSize: CGFloat = 14
    var isMuted = false
    /// The page the text's times and passages are places in.
    var page: BrowserAskReadPage?
    /// Keeps the frozen-prefix cache warm only for live streaming replies so finished turns never evict them.
    var cachesPrefix: Bool = false

    @Environment(\.orbitAskFound) private var found
    @Environment(\.orbitAskLinks) private var links

    private var metrics: OrbitAskTextMetrics { OrbitAskTextMetrics(size: fontSize) }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.text == rhs.text && lhs.fontSize == rhs.fontSize && lhs.isMuted == rhs.isMuted && lhs.page == rhs.page
            && lhs.cachesPrefix == rhs.cachesPrefix
    }

    // MARK: - Body

    var body: some View {
        let pieces = OrbitAskMarkdown.rendered(of: text, about: page, cachesPrefix: cachesPrefix)
        let offsets = found.current == nil ? [] : pieceOffsets(for: pieces.pieces)
        VStack(alignment: .leading, spacing: metrics.blockSpacing) {
            ForEach(pieces.indices, id: \.self) { index in
                switch pieces[index] {
                case .blocks(let blocks):
                    OrbitAskBlocksView(
                        preceding: pieces.precedingText(at: index), blocks: blocks, metrics: metrics, isMuted: isMuted
                    )
                    .equatable()
                    .environment(\.orbitAskFound, found.current == nil ? found : found.after(offsets[index]))
                case .visual(let block):
                    OrbitAskVisualView(block: block, fontSize: fontSize).modifier(OrbitAskEaseIn())
                }
            }
        }
    }

    // MARK: - Actions - Finding

    /// Prefix-sum of Find in Chat match counts before each piece.
    private func pieceOffsets(for pieces: [OrbitAskMarkdown.Piece]) -> [Int] {
        let prose = OrbitAskProse(
            metrics: OrbitAskTextMetrics(size: 14), colorScheme: .light, links: isMuted ? nil : links)
        var offsets: [Int] = []
        offsets.reserveCapacity(pieces.count)
        var total = 0
        for piece in pieces {
            offsets.append(total)
            guard case .blocks(let blocks) = piece else { continue }
            for section in prose.sections(of: blocks) {
                for text in prose.findable(in: section) {
                    total += OrbitAskTextView.places(of: found.words, in: text).count
                }
            }
        }
        return offsets
    }

    // MARK: - Actions - Copying

    @MainActor
    static func copyString(_ text: String) {
        #if os(macOS)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        #else
            UIPasteboard.general.string = text
        #endif
    }

    /// Copies `png`, a picture in that format.
    @MainActor
    static func copyImage(_ png: Data) {
        #if os(macOS)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setData(png, forType: .png)
        #else
            UIPasteboard.general.setData(png, forPasteboardType: UTType.png.identifier)
        #endif
    }

    /// Copies `html` as what a document or a mail shows, and `text` for what only takes text.
    @MainActor
    static func copyRich(html: String, text: String) {
        #if os(macOS)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(html, forType: .html)
            NSPasteboard.general.setString(text, forType: .string)
        #else
            UIPasteboard.general.setItems([[UTType.html.identifier: html, UTType.utf8PlainText.identifier: text]])
        #endif
    }
}

private struct OrbitAskBlocksView: View, Equatable {
    // MARK: - Variables

    let preceding: [BrowserAskMathParser.Block]
    let blocks: [BrowserAskMathParser.Block]
    let metrics: OrbitAskTextMetrics
    let isMuted: Bool

    @State private var prefix = OrbitAskProse.Prefix()
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.orbitAskFound) private var found
    @Environment(\.orbitAskLinks) private var links
    @Environment(\.orbitAskFileOpener) private var fileOpener
    @Environment(\.orbitAskHostFiles) private var hostFiles

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.preceding == rhs.preceding && lhs.blocks == rhs.blocks && lhs.metrics == rhs.metrics
            && lhs.isMuted == rhs.isMuted
    }

    private var prose: OrbitAskProse {
        OrbitAskProse(
            metrics: metrics, colorScheme: colorScheme, isMuted: isMuted, links: isMuted ? nil : links)
    }

    // MARK: - Body

    var body: some View {
        let sections = prose.sections(
            of: blocks, filesApart: fileOpener != nil && hostFiles != nil, preceding: preceding, cache: prefix)
        let offsets = found.current == nil ? [] : sectionOffsets(for: sections)
        VStack(alignment: .leading, spacing: metrics.blockSpacing) {
            ForEach(sections.indices, id: \.self) { index in
                let found = found.current == nil ? found : found.after(offsets[index])
                switch sections[index] {
                case .file(let title, let link):
                    OrbitAskFileRow(title: title, link: link).modifier(OrbitAskEaseIn())
                case .text(let parts):
                    OrbitAskText(parts: parts, found: found, icons: links?.sites.icons ?? [:])
                case .block(let block):
                    view(of: block).environment(\.orbitAskFound, found).modifier(OrbitAskEaseIn())
                }
            }
        }
    }

    // MARK: - Actions - Subviews

    private func sectionOffsets(for sections: [OrbitAskProse.Section]) -> [Int] {
        var offsets: [Int] = []
        offsets.reserveCapacity(sections.count)
        var total = 0
        for section in sections {
            offsets.append(total)
            for text in prose.findable(in: section) {
                total += OrbitAskTextView.places(of: found.words, in: text).count
            }
        }
        return offsets
    }

    @ViewBuilder
    private func view(of block: BrowserAskMathParser.Block) -> some View {
        switch block {
        case .displayMath(let latex):
            // The text behind it is selected in its place, and is its LaTeX.
            BrowserAskDisplayMathBlock(latex: latex, fontSize: metrics.mathSize + 1)
                .background {
                    GeometryReader { OrbitAskText(parts: [OrbitAskStandIn.text("$$\(latex)$$", size: $0.size)]) }
                }
        case .code(let language, let code): OrbitAskCodeBlockView(fence: language, code: code, size: metrics.codeSize)
        case .table(let headers, let alignments, let rows):
            OrbitAskTableView(headers: headers, alignments: alignments, rows: rows, metrics: metrics)
        case .pictures(let pictures): OrbitAskPicturesView(pictures: pictures)
        case .details(let summary, let body):
            OrbitAskDetailsView(summary: summary, content: body, metrics: metrics, isMuted: isMuted)
        case .divider: Divider()
        case .paragraph, .heading, .list: EmptyView()
        }
    }
}

/// What a reply folds away behind a line, opened in place.
private struct OrbitAskDetailsView: View {
    // MARK: - Variables

    let summary: String
    let content: String
    let metrics: OrbitAskTextMetrics
    let isMuted: Bool

    @Environment(\.orbitAskHoldPlace) private var holdPlace
    @Environment(\.orbitAskQuoting) private var quoting
    @Environment(\.orbitAskSource) private var source
    @Environment(\.orbitAskPlaces) private var places
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isOpen: Bool { places?.isOpen(summary, of: source?.turnID) == true }

    // MARK: - Body

    var body: some View {
        VStack(alignment: .leading, spacing: metrics.paragraphSpacing) {
            Button {
                holdPlace()
                withAnimation(OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion)) {
                    places?.toggle(summary, of: source?.turnID)
                }
            } label: {
                HStack(spacing: 6) {
                    OrbitAskChevron(isOpen: isOpen)
                    Text(BrowserAskRichParagraph.inlineMarkdown(summary)).font(metrics.font.weight(.medium))
                }
                .frame(maxWidth: .infinity, minHeight: OrbitAskStepMetrics.rowHeight, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(Text(isOpen ? "Expanded" : "Collapsed"))
            if isOpen {
                OrbitAskMarkdownView(text: content, fontSize: metrics.size, isMuted: isMuted).transition(.opacity)
            }
        }
        .onChange(of: quoting?.leads(to: source) == true, initial: true) {
            if $1, let quote = quoting?.goal?.quote, OrbitAskThoughtView.has(quote, in: content) {
                places?.setOpen(summary, of: source?.turnID)
            }
        }
    }
}

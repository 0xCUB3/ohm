import SwiftUI
import UniformTypeIdentifiers

/// What can be done with a finished visual: over its corner while the pointer
/// is on it on the Mac, in a menu under it on iPhone and iPad.
struct OrbitAskVisualControls: ViewModifier {
    // MARK: - Variables

    let block: OrbitAskVisualBlock
    let theme: OrbitAskVisualTheme
    /// Whether it can be saved as an SVG.
    let isDrawing: Bool
    let expand: (OrbitAskVisualSheet.Page) -> Void
    let picture: @MainActor () async -> CGImage?
    let svg: @MainActor () async -> Data?

    @Environment(\.self) private var environment
    @Environment(\.orbitAskVisualHost) private var host
    @Environment(\.orbitAskVisualTabs) private var tabs
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var isHovered = false
    @State private var wasHovered = false
    @State private var saved: OrbitAskVisualFile?

    // MARK: - Body

    func body(content: Content) -> some View {
        #if os(macOS)
            content
                .overlay(alignment: .topTrailing) {
                    // Made on the first visit, since most visuals never need it.
                    if wasHovered || voiceOver {
                        bar
                            .opacity(isHovered || voiceOver ? 1 : 0)
                            .animation(
                                OhmMotion.resolved(OhmMotion.hoverFade, reduceMotion: reduceMotion), value: isHovered)
                    }
                }
                .contentShape(Rectangle())
                .onHover {
                    isHovered = $0
                    wasHovered = wasHovered || $0
                }
                .contextMenu { items }
                .modifier(OrbitAskVisualSaving(file: $saved))
                .accessibilityElement(children: .contain)
                .accessibilityLabel(Text(verbatim: block.displayTitle))
        #else
            VStack(alignment: .trailing, spacing: 2) {
                content
                Menu("Visual Actions", systemImage: "ellipsis.circle") { items }
                    .labelStyle(.iconOnly)
                    .foregroundStyle(.secondary)
                    .draggable(OrbitAskVisualDrag(name: block.fileName, image: image))
                    .frame(minWidth: 32, minHeight: 32)
                    .contentShape(Rectangle())
            }
            .modifier(OrbitAskVisualSaving(file: $saved))
        #endif
    }

    // MARK: - Actions - Subviews

    #if os(macOS)
        private var bar: some View {
            HStack(spacing: 0) {
                Button("Full Size", systemImage: "arrow.up.left.and.arrow.down.right") { expand(.visual) }
                    .help("Full Size")
                    .draggable(OrbitAskVisualDrag(name: block.fileName, image: image))
                    .frame(width: 26, height: 24)
                Menu("Visual Actions", systemImage: "ellipsis") { items }
                    .menuIndicator(.hidden)
                    .help("Visual Actions")
                    .frame(width: 26, height: 24)
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .menuStyle(.button)
            .controlSize(.small)
            .padding(.horizontal, 3)
            .orbitGlassSurface(in: Capsule(), interactive: true)
            .padding(2)
        }
    #endif

    @ViewBuilder private var items: some View {
        Group {
            Button("Full Size", systemImage: "arrow.up.left.and.arrow.down.right") { expand(.visual) }
            if let ask = host.ask {
                Button("Ask About This", systemImage: "bubble.left.and.text.bubble.right") {
                    ask(String(localized: "About “\(block.displayTitle)”, "))
                }
            }
            if let openPage = tabs.open {
                Button("Open in Tab", systemImage: "plus.square.on.square") { open(with: openPage) }
            }
            Divider()
            Button("Copy Image", systemImage: "doc.on.doc") {
                Task { if let image = await image() { OrbitAskMarkdownView.copyImage(image) } }
            }
            Button("Save Image…", systemImage: "square.and.arrow.down") {
                Task { if let image = await image() { saved = file(image, .png) } }
            }
            Button("Save HTML…", systemImage: "doc.richtext") {
                if let data = page { saved = file(data, .html) }
            }
            if isDrawing {
                Button("Save SVG…", systemImage: "scribble.variable") {
                    Task { if let drawing = await svg() { saved = file(drawing, .svg) } }
                }
            }
            Divider()
            Button("View Source", systemImage: "chevron.left.forwardslash.chevron.right") { expand(.source) }
        }
        .labelStyle(.titleAndIcon)
    }

    // MARK: - Actions

    /// The visual on the chat's own ground, since nothing lies behind a file.
    private func image() async -> Data? {
        guard let picture = await picture() else { return nil }
        let scale: CGFloat = 2
        let renderer = ImageRenderer(
            content: Image(decorative: picture, scale: scale).padding(20).background(theme.ground))
        renderer.scale = scale
        return renderer.cgImage?.ohmPNG
    }

    private func file(_ data: Data, _ type: UTType) -> OrbitAskVisualFile {
        OrbitAskVisualFile(data: data, type: type, name: block.fileName)
    }

    private var page: Data? {
        let look = { OrbitAskVisualTheme(colorScheme: $0, environment: environment, fontSize: theme.fontSize) }
        if block.kind == .chart, let chart = OrbitAskChartSpec.parse(json: block.source),
            let light = OrbitAskChartView.picture(of: chart, theme: look(.light))?.ohmPNG,
            let dark = OrbitAskChartView.picture(of: chart, theme: look(.dark))?.ohmPNG
        {
            return OrbitAskVisualDocument.chartPage(for: chart, light: light, dark: dark)
        }
        return try? OrbitAskVisualDocument.page(
            for: block, light: look(.light), dark: look(.dark), state: host.states?[block.key])
    }

    private func open(with openPage: (URL) -> Void) {
        let folder = FileManager.default.temporaryDirectory.appending(path: "Ohm Visuals/\(UUID().uuidString)")
        let file = folder.appending(path: block.fileName + ".html")
        guard let page,
            (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil,
            (try? page.write(to: file, options: .atomic)) != nil
        else { return }
        openPage(file)
    }
}

extension OrbitAskVisualBlock {
    /// The visual's title as a file name.
    fileprivate var fileName: String {
        let refused = CharacterSet(charactersIn: "/\\:?%*|\"<>").union(.newlines).union(.controlCharacters)
        let words = displayTitle.components(separatedBy: refused).joined(separator: " ")
        return String(words.trimmingCharacters(in: CharacterSet(charactersIn: " .")).prefix(80))
    }
}

/// A picture or drawing on its way to a file.
struct OrbitAskVisualFile: FileDocument {
    // MARK: - Static Variables

    static let readableContentTypes: [UTType] = []
    static let writableContentTypes: [UTType] = [.png, .svg, .html]

    // MARK: - Variables

    let data: Data
    let type: UTType
    let name: String

    // MARK: - Initializers

    init(data: Data, type: UTType, name: String) {
        self.data = data
        self.type = type
        self.name = name
    }

    init(configuration: ReadConfiguration) throws {
        throw CocoaError(.featureUnsupported)
    }

    // MARK: - Actions

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

private struct OrbitAskVisualSaving: ViewModifier {
    @Binding var file: OrbitAskVisualFile?

    func body(content: Content) -> some View {
        content.fileExporter(
            isPresented: Binding(get: { file != nil }, set: { if !$0 { file = nil } }),
            document: file, contentType: file?.type ?? .png, defaultFilename: file?.name
        ) { _ in }
    }
}

/// Render only if the drop destination requests the image.
private nonisolated struct OrbitAskVisualDrag: Transferable {
    let name: String
    let image: @MainActor @Sendable () async -> Data?

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation<Self>(exportedContentType: .png) { item in
            guard let data = await item.image() else { throw CocoaError(.fileReadUnknown) }
            return data
        }
        .suggestedFileName { $0.name }
    }
}

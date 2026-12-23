import SwiftUI

/// A visual with room to spare: full size with zoom, or its source.
struct OrbitAskVisualSheet: View {
    // MARK: - Types

    enum Page: Hashable, Identifiable {
        case visual
        case source

        var id: Self { self }
    }

    // MARK: - Static Variables

    private static let zooms: ClosedRange<CGFloat> = 0.5...3

    // MARK: - Variables

    let block: OrbitAskVisualBlock
    let theme: OrbitAskVisualTheme
    @State var page: Page
    let model: OrbitAskVisualModel
    let hasMoments: Bool
    let perform: (OrbitAskVisualRequest) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var document: OrbitAskVisualDocument?
    @State private var zoom: CGFloat = 1
    @State private var isFinding = false
    @State private var query = ""
    @FocusState private var focused: Bool

    private var chart: OrbitAskChartSpec? {
        block.kind == .chart ? OrbitAskChartSpec.parse(json: block.source) : nil
    }

    // MARK: - Body

    var body: some View {
        framed
            .task { await draw() }
            .onChange(of: theme) { document?.apply(theme) }
            .onDisappear { document?.clear() }
    }

    // MARK: - Actions - Subviews

    #if os(macOS)
        // A Mac sheet has no toolbar to put these in.
        private var framed: some View {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Text(verbatim: block.displayTitle).font(.headline).lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    picker
                    HStack(spacing: 12) {
                        HStack(spacing: 8) { tools }.labelStyle(.iconOnly).buttonStyle(.borderless)
                        done
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                Divider()
                shown
            }
            .frame(minWidth: 520, idealWidth: 920, minHeight: 400, idealHeight: 660)
            .presentationSizing(.fitted)
        }
    #else
        private var framed: some View {
            NavigationStack {
                shown
                    .navigationTitle(Text(verbatim: block.displayTitle))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) { done }
                        ToolbarItemGroup(placement: .bottomBar) {
                            picker
                            Spacer()
                            tools
                        }
                    }
            }
        }
    #endif

    private var shown: some View {
        Group {
            switch page {
            case .visual: visual
            case .source: source
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .top) {
            if isFinding && page == .visual {
                HStack {
                    TextField("Find", text: $query)
                        .focused($focused)
                        .onSubmit { find() }
                        .onChange(of: query) { find() }
                    Button("Previous", systemImage: "chevron.up") { find(backwards: true) }
                    Button("Next", systemImage: "chevron.down") { find() }
                    Button("Close", systemImage: "xmark") { closeFind() }
                }
                .labelStyle(.iconOnly)
                .padding(12)
                .onAppear { focused = true }
            }
        }
    }

    private var picker: some View {
        Picker("View", selection: $page) {
            Text("Visual").tag(Page.visual)
            Text("Source").tag(Page.source)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
    }

    private var done: some View {
        Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
    }

    @ViewBuilder private var tools: some View {
        if page == .source {
            Button("Copy", systemImage: "doc.on.doc") { OrbitAskMarkdownView.copyString(block.source) }
                .help("Copy")
        } else if chart == nil {
            Button("Find", systemImage: "magnifyingglass") {
                if isFinding { closeFind() } else { isFinding = true }
            }
            .keyboardShortcut("f")
            .help("Find")
            Button("Zoom Out", systemImage: "minus.magnifyingglass") { zoom(to: zoom - 0.25) }
                .keyboardShortcut("-")
                .disabled(zoom <= Self.zooms.lowerBound)
                .help("Zoom Out")
            Button("Zoom In", systemImage: "plus.magnifyingglass") { zoom(to: zoom + 0.25) }
                .keyboardShortcut("+")
                .disabled(zoom >= Self.zooms.upperBound)
                .help("Zoom In")
        }
    }

    @ViewBuilder private var visual: some View {
        if let chart {
            OrbitAskChartView(spec: chart, theme: theme, fills: true).padding(24)
        } else if let document {
            OrbitAskVisualSurface(webView: document.webView)
        }
    }

    private var source: some View {
        ScrollView {
            Text(verbatim: block.source)
                .font(.system(size: 12.5, design: .monospaced))
                .textSelection(.enabled)
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }

    // MARK: - Actions

    private func draw() async {
        guard block.kind != .chart, document == nil else { return }
        let document = OrbitAskVisualDocument()
        document.onState = { [weak model] state in model?.restore(state) }
        document.onRequest = { request in
            dismiss()
            perform(request)
        }
        self.document = document
        _ = try? await document.draw(
            OrbitAskVisualDrawing(
                block: block, theme: theme, state: await model.currentState(), hasMoments: hasMoments, isFullSize: true)
        )
    }

    private func find(backwards: Bool = false) {
        document?.webView.performFind(query, configuration: .init(backwards: backwards)) { _ in }
    }

    private func closeFind() {
        isFinding = false
        query = ""
        find()
    }

    private func zoom(to next: CGFloat) {
        zoom = min(max(next, Self.zooms.lowerBound), Self.zooms.upperBound)
        document?.webView.pageZoom = zoom
    }
}

import Observation
import OhmCore
import SwiftUI
import UniformTypeIdentifiers

/// A local or remote file open in `OrbitAskFilePreviewSheet`.
struct OrbitAskPreviewedFile: Identifiable, Equatable {
    // MARK: - Variables

    let id: UUID
    let url: URL
    let link: ChatFileLink
    let hostName: String?
    /// The paired Mac it is on, as its own kind of Mac.
    let hostSymbol: String
    let isRemote: Bool

    // MARK: - Initializers

    init(
        id: UUID = UUID(), url: URL, link: ChatFileLink, hostName: String? = nil,
        hostSymbol: String = "desktopcomputer", isRemote: Bool = false
    ) {
        self.id = id
        self.url = url
        self.link = link
        self.hostName = hostName
        self.hostSymbol = hostSymbol
        self.isRemote = isRemote
    }
}

/// Fetches a file linked from a paired Mac's reply, reporting progress, supporting cancellation,
/// and handing the finished local copy to the platform's previewer.
@Observable
@MainActor
final class OrbitAskFileOpener {
    // MARK: - Types

    enum State: Equatable {
        case idle
        case loading(link: ChatFileLink, received: Int, total: Int, macName: String?, fromRow: Bool)

        var loadingLink: ChatFileLink? {
            if case .loading(let link, _, _, _, _) = self { link } else { nil }
        }

        var isInlineLoading: Bool {
            if case .loading(_, _, _, _, let fromRow) = self { !fromRow } else { false }
        }
    }

    // MARK: - Variables

    private(set) var state = State.idle
    @ObservationIgnored var present: ((URL, ChatFileLink) -> Void)?
    @ObservationIgnored var onFailure: ((String) -> Void)?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var activeID: UUID?

    // MARK: - Actions

    func isLoading(_ link: ChatFileLink) -> Bool {
        state.loadingLink == link
    }

    func open(_ link: ChatFileLink, from host: OrbitAskHostFiles, fromRow: Bool) {
        cancel()
        let requestID = UUID()
        activeID = requestID
        state = .loading(link: link, received: 0, total: 0, macName: host.macName, fromRow: fromRow)
        task = Task { [weak self] in
            defer {
                if self?.activeID == requestID {
                    self?.task = nil
                    self?.activeID = nil
                    self?.state = .idle
                }
            }
            if !host.isReachable, let kept = await host.kept(link.path, pixels: nil) {
                guard !Task.isCancelled, self?.activeID == requestID else { return }
                self?.present?(kept, link)
                return
            }
            let answer = await host.file(link.path, pixels: nil) { [weak self] received, total in
                Task { @MainActor [weak self] in
                    guard let self, self.activeID == requestID, !Task.isCancelled else { return }
                    self.state = .loading(
                        link: link, received: received, total: total, macName: host.macName, fromRow: fromRow)
                }
            }
            guard !Task.isCancelled, self?.activeID == requestID else { return }
            switch answer {
            case .file(let url):
                self?.present?(url, link)
            case .away:
                let message =
                    host.macName.map { String(localized: "\($0) is offline. Try again when it connects.") }
                    ?? String(localized: "Your Mac is offline. Try again when it connects.")
                self?.onFailure?(message)
            case .refused:
                self?.onFailure?(
                    String(localized: "Couldn’t open “\(link.filename)”. It may have been moved or removed."))
            }
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        activeID = nil
        state = .idle
    }
}

extension EnvironmentValues {
    @Entry var orbitAskFileOpener: OrbitAskFileOpener?
}

/// Compact native row for a standalone file link in a reply (icon, name, size, progress, cancel).
struct OrbitAskFileRow: View {
    // MARK: - Static Variables

    private static let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)

    // MARK: - Variables

    let title: String
    let link: ChatFileLink

    @Environment(\.orbitAskHostFiles) private var hostFiles
    @Environment(\.orbitAskFileOpener) private var opener
    @State private var cachedSize: Int64?

    private var loadingProgress: (received: Int, total: Int)? {
        guard let opener,
            case .loading(let loadingLink, let received, let total, _, _) = opener.state,
            loadingLink == link
        else { return nil }
        return (received, total)
    }

    private var symbol: String {
        Self.symbol(for: link)
    }

    private var subtitle: String? {
        if let progress = loadingProgress {
            return Self.progressLabel(received: progress.received, total: progress.total)
        }
        var parts: [String] = []
        if let cachedSize {
            parts.append(ByteCountFormatter.string(fromByteCount: cachedSize, countStyle: .file))
        } else if !link.filename.isEmpty, link.filename != title {
            parts.append(link.filename)
        }
        if let page = link.page, link.isPDF {
            parts.append(String(localized: "Page \(page)"))
        } else if let rangeLabel = Self.lineRangeLabel(for: link.lineRange) {
            parts.append(rangeLabel)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    // MARK: - Body

    var body: some View {
        let isLoading = loadingProgress != nil
        Button(action: open) { label(isLoading: isLoading) }
            .buttonStyle(OrbitFavoriteTileButtonStyle(pressedScale: 0.985))
            .overlay(alignment: .trailing) {
                if isLoading {
                    Button("Cancel", systemImage: "xmark.circle.fill") { opener?.cancel() }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .frame(width: 30, height: 30)
                        .contentShape(Circle())
                        .padding(.trailing, 12)
                }
            }
            .task(id: hostFiles) {
                guard let kept = await hostFiles?.kept(link.path, pixels: nil) else { return }
                let size =
                    (try? FileManager.default.attributesOfItem(atPath: kept.path(percentEncoded: false))[.size])
                    as? Int64
                cachedSize = size
            }
    }

    // MARK: - Actions - Subviews

    private func label(isLoading: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 28)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: title.isEmpty ? link.filename : title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let progress = loadingProgress, progress.total > 0 {
                    ProgressView(value: Double(progress.received), total: Double(progress.total))
                        .controlSize(.small)
                }
                if let subtitle {
                    Text(verbatim: subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if isLoading {
                // Cancel lies over this place, since a button can't hold another.
                Color.clear.frame(width: 30, height: 30)
            } else {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(.fill.quaternary, in: Self.shape)
        .contentShape(Self.shape)
    }

    // MARK: - Actions

    private func open() {
        guard loadingProgress == nil, let opener, let hostFiles else { return }
        opener.open(link, from: hostFiles, fromRow: true)
    }

    static func symbol(for link: ChatFileLink) -> String {
        let ext = (link.filename as NSString).pathExtension.lowercased()
        if link.isPDF { return "doc.richtext" }
        if ext == "csv" || ext == "tsv" { return "tablecells" }
        if ext == "md" || ext == "markdown" || ext == "mdx" || ext == "txt" || ext == "text" || ext == "log"
            || ext == "rst"
        {
            return "doc.text"
        }
        if link.isCodeOrText { return "chevron.left.forwardslash.chevron.right" }
        guard let type = UTType(filenameExtension: ext) else {
            return "doc"
        }
        if type.conforms(to: .spreadsheet) { return "tablecells" }
        if type.conforms(to: .presentation) { return "rectangle.on.rectangle" }
        if type.conforms(to: .image) { return "photo" }
        if type.conforms(to: .audiovisualContent) { return "play.rectangle" }
        return "doc"
    }

    static func lineRangeLabel(for range: ClosedRange<Int>?) -> String? {
        guard let range else { return nil }
        if range.lowerBound == range.upperBound {
            return "L\(range.lowerBound)"
        }
        return "L\(range.lowerBound)-L\(range.upperBound)"
    }

    static func progressLabel(received: Int, total: Int) -> String {
        guard total > 0 else { return String(localized: "Loading…") }
        let got = ByteCountFormatter.string(fromByteCount: Int64(received), countStyle: .file)
        let whole = ByteCountFormatter.string(fromByteCount: Int64(total), countStyle: .file)
        return String(localized: "\(got) of \(whole)")
    }
}

/// Compact floating progress bar shown while an inline file link is downloading from a paired Mac.
struct OrbitAskFileProgressBar: View {
    // MARK: - Variables

    let opener: OrbitAskFileOpener

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // MARK: - Body

    var body: some View {
        Group { bar }
            .animation(
                OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion), value: opener.state.isInlineLoading)
    }

    // MARK: - Actions - Subviews

    @ViewBuilder
    private var bar: some View {
        if case .loading(let link, let received, let total, _, let fromRow) = opener.state, !fromRow {
            HStack(spacing: 10) {
                Image(systemName: OrbitAskFileRow.symbol(for: link))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: link.filename)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if total > 0 {
                        ProgressView(value: Double(received), total: Double(total))
                            .controlSize(.small)
                    } else {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Text(verbatim: OrbitAskFileRow.progressLabel(received: received, total: total))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Button("Cancel", systemImage: "xmark.circle.fill") {
                    opener.cancel()
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .frame(width: 30, height: 30)
                .contentShape(Circle())
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: 420)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(.separator, lineWidth: 0.5)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
            .transition(OhmMotion.inPlaceTransition)
        }
    }
}

/// Native code and plain-text preview sheet for local and paired-Mac linked files.
struct OrbitAskFilePreviewSheet: View {
    // MARK: - Types

    private struct LineSpan: Sendable {
        let token: OrbitCodeLanguage.Token
        let utf16Start: Int
        let utf16Length: Int
    }

    private struct FileLine: Identifiable, Sendable {
        let number: Int
        let text: String
        let spans: [LineSpan]

        var id: Int { number }
    }

    private struct LoadedFile: Sendable {
        let lines: [FileLine]
        let totalLineCount: Int
        let fileSize: Int64
        let fullText: String?
        let displayText: String
        let isTruncated: Bool
    }

    private enum LoadState: Sendable {
        case loading
        case loaded(LoadedFile)
        case missing
        case binaryOrUnreadable(fileSize: Int64?)
    }

    // MARK: - Static Variables

    nonisolated private static let maxDisplayBytes = 500 * 1024
    nonisolated private static let maxDisplayLines = 10_000
    nonisolated private static let maxCopyBytes = 5 * 1024 * 1024
    nonisolated private static let maxHighlightBytes = 250 * 1024
    nonisolated private static let maxHighlightLines = 5_000
    nonisolated private static let sniffSize = 4096

    // MARK: - Variables

    let file: OrbitAskPreviewedFile
    var workspacePath: String?
    var onOpenExternal: ((URL) -> Void)?
    var onRevealInFinder: ((URL) -> Void)?
    var onCopyText: ((String) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.ohmAccent) private var ohmAccent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var isSearchFocused: Bool
    @State private var loadState = LoadState.loading
    @State private var searchQuery = ""
    @State private var matchingLines: [Int] = []
    @State private var activeMatchIndex = 0
    @State private var didCopyContents = false
    @State private var didInitialScroll = false
    @State private var scrollTarget: Int?
    @State private var codeViewportWidth: CGFloat = 0
    /// Whether the find bar shows. ⌘F brings it out on the Mac, and touch always has it.
    #if os(macOS)
        @State private var showsFind = false
    #else
        @State private var showsFind = true
    #endif

    private var activeMatchLine: Int? {
        guard !matchingLines.isEmpty, matchingLines.indices.contains(activeMatchIndex) else { return nil }
        return matchingLines[activeMatchIndex]
    }

    private var matchingLineSet: Set<Int> {
        Set(matchingLines)
    }

    private var canReveal: Bool {
        #if os(macOS)
            return onRevealInFinder != nil || !file.isRemote
        #else
            return onRevealInFinder != nil
        #endif
    }

    private var canOpenExternal: Bool {
        #if os(macOS)
            return true
        #else
            return onOpenExternal != nil
        #endif
    }

    private var hostBadgeTitle: String? {
        if let hostName = file.hostName, !hostName.isEmpty {
            return hostName
        }
        return file.isRemote ? String(localized: "Remote Mac") : nil
    }

    // MARK: - Body

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            if case .loaded(let loaded) = loadState {
                if showsFind {
                    VStack(spacing: 0) {
                        findBar
                        Divider()
                    }
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                }
                codeBody(loaded)
                if loaded.isTruncated {
                    Divider()
                    truncationBanner(loaded)
                }
            } else {
                stateBody
            }
        }
        #if os(macOS)
            .frame(minWidth: 680, idealWidth: 820, minHeight: 500, idealHeight: 640)
        #endif
        .task(id: file.url) {
            didInitialScroll = false
            loadState = .loading
            let loaded = await Self.loadFile(at: file.url, filename: file.link.filename)
            guard !Task.isCancelled else { return }
            loadState = loaded
            updateMatches()
            if case .loaded = loaded, let lower = file.link.lineRange?.lowerBound, !didInitialScroll {
                didInitialScroll = true
                scrollTarget = lower
            }
        }
        .onChange(of: searchQuery) {
            activeMatchIndex = 0
            updateMatches()
            if let first = matchingLines.first {
                scrollTarget = first
            }
        }
        .onKeyPress(keys: [.escape]) { _ in
            if canCloseFind { closeFind() } else { dismiss() }
            return .handled
        }
        .background {
            Button("Find", action: find)
                .keyboardShortcut("f", modifiers: .command)
                .hidden()
        }
    }

    private var headerBar: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: OrbitAskFileRow.symbol(for: file.link))
                .font(.title3)
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 28)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(verbatim: file.link.filename)
                        .font(.headline)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if let hostBadgeTitle {
                        Label(hostBadgeTitle, systemImage: file.hostSymbol)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(.fill.tertiary, in: Capsule())
                            .lineLimit(1)
                    }

                    if let rangeLabel = OrbitAskFileRow.lineRangeLabel(for: file.link.lineRange) {
                        Button {
                            if let lower = file.link.lineRange?.lowerBound {
                                scrollTarget = lower
                            }
                        } label: {
                            Text(verbatim: "#\(rangeLabel)")
                                .font(.caption2.weight(.medium).monospaced())
                                .foregroundStyle(ohmAccent)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(ohmAccent.opacity(0.12), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(String(localized: "Jump to \(rangeLabel)"))
                    }
                }

                HStack(spacing: 6) {
                    Text(verbatim: file.link.path)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if let meta = metadataSummary {
                        Text(verbatim: "·")
                            .accessibilityHidden(true)
                        Text(verbatim: meta)
                            .fixedSize()
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            headerActions
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var metadataSummary: String? {
        var parts: [String] = []
        switch loadState {
        case .loading:
            break
        case .loaded(let loaded):
            parts.append(ByteCountFormatter.string(fromByteCount: loaded.fileSize, countStyle: .file))
            let lineLabel =
                loaded.totalLineCount == 1
                ? String(localized: "1 line")
                : String(localized: "\(loaded.totalLineCount) lines")
            parts.append(lineLabel)
        case .missing:
            parts.append(String(localized: "Not found"))
        case .binaryOrUnreadable(let fileSize):
            if let fileSize {
                parts.append(ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file))
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    @ViewBuilder
    private var headerActions: some View {
        HStack(spacing: 6) {
            if case .loaded(let loaded) = loadState {
                Button {
                    copyContents(loaded.fullText ?? loaded.displayText)
                } label: {
                    Label(
                        didCopyContents ? String(localized: "Copied") : String(localized: "Copy"),
                        systemImage: didCopyContents ? "checkmark" : "doc.on.doc")
                }
                .controlSize(.small)
                #if os(macOS)
                    .help(String(localized: "Copy file contents"))
                #endif
            }

            #if os(macOS)
                if !file.isRemote, !isMissing, !file.link.opensInBrowserTab,
                    OrbitAskFileSafety.assess(url: file.url).allowsEditor,
                    let editor = OrbitAskEditorStore.shared.primaryApp(for: file.url)
                {
                    Button {
                        OrbitAskEditorStore.shared.open(
                            file.url,
                            line: file.link.lineRange?.lowerBound,
                            column: file.link.column,
                            workspacePath: workspacePath,
                            in: editor,
                            rememberChoice: true)
                    } label: {
                        Label {
                            Text(String(localized: "Open in \(editor.title)"))
                        } icon: {
                            Image(nsImage: OrbitAskEditorStore.shared.icon(forAppAt: editor.url))
                        }
                    }
                    .controlSize(.small)
                }
            #endif

            Menu {
                Group {
                    #if os(macOS)
                        if case .loaded = loadState {
                            Button("Find…", systemImage: "magnifyingglass", action: find)
                        }
                    #endif
                    Button("Copy Path", systemImage: "link") { copyText(file.link.path) }
                    Button("Copy Name", systemImage: "textformat") { copyText(file.link.filename) }
                    if canReveal, !isMissing {
                        Button("Show in Finder", systemImage: "folder", action: revealFile)
                    }
                    if canOpenExternal, !isMissing {
                        Button(
                            file.link.opensInBrowserTab ? "Open in New Tab" : "Open",
                            systemImage: file.link.opensInBrowserTab ? "plus.square" : "arrow.up.forward.square",
                            action: openExternal)
                    }
                }
                .labelStyle(.titleAndIcon)
            } label: {
                Label("More", systemImage: "ellipsis.circle")
                    .labelStyle(.iconOnly)
            }
            .menuIndicator(.hidden)
            .controlSize(.small)
            .fixedSize()
            .help("More")

            Button("Done") {
                dismiss()
            }
            // Escape closes the find bar first.
            .keyboardShortcut(canCloseFind ? nil : .cancelAction)
            .controlSize(.small)
        }
        .buttonStyle(.bordered)
    }

    private var findBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)

            TextField(String(localized: "Find in file"), text: $searchQuery)
                .textFieldStyle(.plain)
                .font(.subheadline)
                .focused($isSearchFocused)
                .autocorrectionDisabled()
                #if !os(macOS)
                    .textInputAutocapitalization(.never)
                #endif
                .onSubmit {
                    stepMatch(forward: true)
                }

            if !searchQuery.isEmpty {
                Text(verbatim: matchSummary)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .fixedSize()

                Button("Previous match", systemImage: "chevron.up") {
                    stepMatch(forward: false)
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .disabled(matchingLines.isEmpty)

                Button("Next match", systemImage: "chevron.down") {
                    stepMatch(forward: true)
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .disabled(matchingLines.isEmpty)

            }
            if canCloseFind {
                Button("Close Find", systemImage: "xmark.circle.fill", action: closeFind)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .keyboardShortcut(.cancelAction)
            } else if !searchQuery.isEmpty {
                Button("Clear search", systemImage: "xmark.circle.fill") {
                    searchQuery = ""
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(.fill.quaternary)
        #if os(macOS)
            .onAppear { isSearchFocused = true }
        #endif
    }

    private var matchSummary: String {
        guard !matchingLines.isEmpty else { return String(localized: "No matches") }
        return String(localized: "\(activeMatchIndex + 1) of \(matchingLines.count)")
    }

    private var stateBody: some View {
        Group {
            switch loadState {
            case .loading:
                ProgressView()
                    .controlSize(.regular)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .missing:
                ContentUnavailableView {
                    Label(file.link.filename, systemImage: "doc.questionmark")
                } description: {
                    Text(String(localized: "This file is no longer at \(file.link.path)."))
                } actions: {
                    HStack(spacing: 10) {
                        Button("Copy Path", systemImage: "link") {
                            copyText(file.link.path)
                        }
                        .buttonStyle(.bordered)
                        #if os(macOS)
                            let parent = file.url.deletingLastPathComponent()
                            if FileManager.default.fileExists(atPath: parent.path(percentEncoded: false)) {
                                Button("Show Folder in Finder", systemImage: "folder") {
                                    NSWorkspace.shared.activateFileViewerSelecting([parent])
                                }
                                .buttonStyle(.bordered)
                            }
                        #endif
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .binaryOrUnreadable(let fileSize):
                ContentUnavailableView {
                    Label(file.link.filename, systemImage: OrbitAskFileRow.symbol(for: file.link))
                } description: {
                    if let fileSize {
                        let sizeText = ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file)
                        Text(String(localized: "This file (\(sizeText)) can’t be previewed as UTF-8 text."))
                    } else {
                        Text(String(localized: "This file can’t be previewed as UTF-8 text."))
                    }
                } actions: {
                    HStack(spacing: 10) {
                        if canReveal {
                            Button("Show in Finder", systemImage: "folder") {
                                revealFile()
                            }
                            .buttonStyle(.bordered)
                        }
                        if canOpenExternal {
                            Button("Open", systemImage: "arrow.up.forward.square") {
                                openExternal()
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .loaded:
                EmptyView()
            }
        }
    }

    private func codeBody(_ loaded: LoadedFile) -> some View {
        let digitCount = max(2, String(loaded.lines.last?.number ?? loaded.totalLineCount).count)
        let gutterWidth = CGFloat(digitCount) * 8.2 + 16
        let matches = matchingLineSet
        let currentMatch = activeMatchLine
        let targetRange = file.link.lineRange

        return ScrollViewReader { proxy in
            ScrollView([.vertical, .horizontal]) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(loaded.lines) { line in
                        codeRow(
                            line,
                            gutterWidth: gutterWidth,
                            isHighlighted: targetRange?.contains(line.number) == true,
                            isMatch: matches.contains(line.number),
                            isActiveMatch: currentMatch == line.number
                        )
                        .id(line.number)
                    }
                }
                .padding(.vertical, 8)
                .frame(minWidth: codeViewportWidth > 0 ? codeViewportWidth : nil, alignment: .leading)
            }
            .onGeometryChange(for: CGFloat.self) {
                $0.size.width
            } action: { width in
                codeViewportWidth = width
            }
            .onChange(of: scrollTarget, initial: true) { _, target in
                guard let target else { return }
                Task { @MainActor in
                    await Task.yield()
                    let animation = OhmMotion.resolved(OhmMotion.hoverFade, reduceMotion: reduceMotion)
                    let anchor = UnitPoint(x: 0, y: 0.5)
                    if let animation {
                        withAnimation(animation) {
                            proxy.scrollTo(target, anchor: anchor)
                        }
                    } else {
                        proxy.scrollTo(target, anchor: anchor)
                    }
                    if scrollTarget == target {
                        scrollTarget = nil
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func codeRow(
        _ line: FileLine,
        gutterWidth: CGFloat,
        isHighlighted: Bool,
        isMatch: Bool,
        isActiveMatch: Bool
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(verbatim: String(line.number))
                .font(.system(size: 11.5, design: .monospaced).monospacedDigit())
                .foregroundStyle(isHighlighted ? ohmAccent : Color.secondary.opacity(0.6))
                .frame(width: gutterWidth, alignment: .trailing)
                .padding(.trailing, 10)
                .overlay(alignment: .leading) {
                    if isHighlighted {
                        Rectangle()
                            .fill(ohmAccent)
                            .frame(width: 2.5)
                    }
                }
                .overlay(alignment: .trailing) {
                    Rectangle()
                        .fill(.separator.opacity(0.5))
                        .frame(width: 0.5)
                }

            Text(attributedLine(line))
                .font(.system(size: 12.5, design: .monospaced))
                .textSelection(.enabled)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.leading, 12)
                .padding(.trailing, 20)
                .padding(.vertical, 1.5)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(rowBackground(isHighlighted: isHighlighted, isMatch: isMatch, isActiveMatch: isActiveMatch))
    }

    private func rowBackground(isHighlighted: Bool, isMatch: Bool, isActiveMatch: Bool) -> Color {
        if isActiveMatch {
            return ohmAccent.opacity(colorScheme == .dark ? 0.28 : 0.20)
        }
        if isMatch {
            return Color.yellow.opacity(colorScheme == .dark ? 0.16 : 0.22)
        }
        if isHighlighted {
            return ohmAccent.opacity(colorScheme == .dark ? 0.14 : 0.09)
        }
        return .clear
    }

    private func truncationBanner(_ loaded: LoadedFile) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "info.circle")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(
                String(
                    localized:
                        "Showing first \(loaded.lines.count) of \(loaded.totalLineCount) lines. Copy or open to view the full file."
                )
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            Spacer()
            if loaded.fullText != nil {
                Button("Copy Full File") {
                    if let fullText = loaded.fullText {
                        copyContents(fullText)
                    }
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
            }
            if canOpenExternal {
                Button("Open") {
                    openExternal()
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.fill.quaternary)
    }

    // MARK: - Actions

    private func attributedLine(_ line: FileLine) -> AttributedString {
        var result = AttributedString(line.text.isEmpty ? " " : line.text)
        guard !line.text.isEmpty else { return result }
        let utf16Count = line.text.utf16.count
        for span in line.spans {
            let startOffset = max(0, min(span.utf16Start, utf16Count))
            let endOffset = max(startOffset, min(span.utf16Start + span.utf16Length, utf16Count))
            guard endOffset > startOffset,
                let utf16Start = line.text.utf16.index(
                    line.text.utf16.startIndex, offsetBy: startOffset, limitedBy: line.text.utf16.endIndex),
                let utf16End = line.text.utf16.index(
                    line.text.utf16.startIndex, offsetBy: endOffset, limitedBy: line.text.utf16.endIndex),
                let stringStart = String.Index(utf16Start, within: line.text),
                let stringEnd = String.Index(utf16End, within: line.text),
                let attrStart = AttributedString.Index(stringStart, within: result),
                let attrEnd = AttributedString.Index(stringEnd, within: result)
            else { continue }
            result[attrStart..<attrEnd].foregroundColor = tokenColor(span.token)
        }
        return result
    }

    private func tokenColor(_ token: OrbitCodeLanguage.Token) -> Color {
        let isDark = colorScheme == .dark
        switch token {
        case .comment: return isDark ? Self.color(0x8B949E) : Self.color(0x6E7781)
        case .string: return isDark ? Self.color(0x7EC699) : Self.color(0x1A7F4B)
        case .keyword: return isDark ? Self.color(0xD58CE8) : Self.color(0xA626A4)
        case .number: return isDark ? Self.color(0xE5A463) : Self.color(0xB35900)
        case .type: return isDark ? Self.color(0x6CC7DB) : Self.color(0x0E7490)
        case .function: return isDark ? Self.color(0xA99BFF) : Self.color(0x5B45D6)
        case .key: return isDark ? Self.color(0x7FB8FF) : Self.color(0x0F5DB8)
        case .added: return isDark ? Self.color(0x5BD078) : Self.color(0x1A7F37)
        case .removed: return isDark ? Self.color(0xFF8A84) : Self.color(0xC62A35)
        }
    }

    private func updateMatches() {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, case .loaded(let loaded) = loadState else {
            matchingLines = []
            activeMatchIndex = 0
            return
        }
        matchingLines = loaded.lines.compactMap { line in
            line.text.localizedCaseInsensitiveContains(trimmed) ? line.number : nil
        }
        if activeMatchIndex >= matchingLines.count {
            activeMatchIndex = 0
        }
    }

    private func stepMatch(forward: Bool) {
        guard !matchingLines.isEmpty else { return }
        if forward {
            activeMatchIndex = (activeMatchIndex + 1) % matchingLines.count
        } else {
            activeMatchIndex = (activeMatchIndex - 1 + matchingLines.count) % matchingLines.count
        }
        scrollTarget = matchingLines[activeMatchIndex]
    }

    private var canCloseFind: Bool {
        #if os(macOS)
            showsFind
        #else
            false
        #endif
    }

    private func find() {
        guard case .loaded = loadState else { return }
        withAnimation(OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion)) { showsFind = true }
        isSearchFocused = true
    }

    private func closeFind() {
        searchQuery = ""
        withAnimation(OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion)) { showsFind = false }
    }

    private func copyContents(_ text: String) {
        copyText(text)
        let animation = OhmMotion.resolved(OhmMotion.micro, reduceMotion: reduceMotion)
        withAnimation(animation) { didCopyContents = true }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            withAnimation(animation) { didCopyContents = false }
        }
    }

    private func copyText(_ text: String) {
        if let onCopyText { onCopyText(text) } else { OrbitAskMarkdownView.copyString(text) }
    }

    private func revealFile() {
        if let onRevealInFinder {
            onRevealInFinder(file.url)
            return
        }
        #if os(macOS)
            NSWorkspace.shared.activateFileViewerSelecting([file.url])
        #endif
    }

    private var isMissing: Bool {
        if case .missing = loadState { true } else { false }
    }

    private func openExternal() {
        if let onOpenExternal {
            onOpenExternal(file.url)
            return
        }
        #if os(macOS)
            guard OrbitAskFileSafety.assess(url: file.url) != .notRegular else { return }
            OrbitAskEditorStore.shared.open(
                file.url,
                line: file.link.lineRange?.lowerBound,
                column: file.link.column,
                workspacePath: workspacePath)
        #endif
    }

    private static func color(_ hex: UInt32) -> Color {
        Color(
            red: Double((hex >> 16) & 0xFF) / 255.0,
            green: Double((hex >> 8) & 0xFF) / 255.0,
            blue: Double(hex & 0xFF) / 255.0
        )
    }

    private static func loadFile(at url: URL, filename: String) async -> LoadState {
        await Task.detached(priority: .userInitiated) {
            let path = url.path(percentEncoded: false)
            guard FileManager.default.fileExists(atPath: path) else {
                return .missing
            }
            let attrs = try? FileManager.default.attributesOfItem(atPath: path)
            let fileSize = (attrs?[.size] as? Int64) ?? 0
            guard let handle = try? FileHandle(forReadingFrom: url) else {
                return .binaryOrUnreadable(fileSize: fileSize > 0 ? fileSize : nil)
            }
            defer { try? handle.close() }

            let sniff = (try? handle.read(upToCount: sniffSize)) ?? Data()
            if sniff.contains(0) {
                return .binaryOrUnreadable(fileSize: fileSize)
            }

            try? handle.seek(toOffset: 0)
            let readLimit = min(Int64(maxCopyBytes), fileSize)
            let rawData: Data
            if fileSize <= maxCopyBytes {
                rawData = (try? handle.readToEnd()) ?? Data()
            } else {
                rawData = (try? handle.read(upToCount: maxDisplayBytes)) ?? Data()
            }

            guard let decoded = decodeUTF8(rawData, allowTrailingCut: fileSize > readLimit) else {
                return .binaryOrUnreadable(fileSize: fileSize)
            }

            let normalized = decoded.replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
            let withoutFinalNewline = normalized.hasSuffix("\n") ? String(normalized.dropLast()) : normalized
            let allLines = withoutFinalNewline.isEmpty ? [""] : withoutFinalNewline.components(separatedBy: "\n")
            let totalLineCount = allLines.count

            var byteCount = 0
            var keptLines: [String] = []
            var wasTruncated = fileSize > maxCopyBytes
            for line in allLines {
                if keptLines.count >= maxDisplayLines {
                    wasTruncated = true
                    break
                }
                let nextBytes = byteCount + line.utf8.count + 1
                if !keptLines.isEmpty, nextBytes > maxDisplayBytes {
                    wasTruncated = true
                    break
                }
                keptLines.append(line)
                byteCount = nextBytes
            }

            let displayText = keptLines.joined(separator: "\n")
            let shouldHighlight =
                displayText.utf8.count <= maxHighlightBytes && keptLines.count <= maxHighlightLines
            let spansByLine: [[LineSpan]]
            if shouldHighlight {
                let rawSpans = OrbitCodeLanguage.ofFile(filename).spans(in: displayText)
                spansByLine = partition(spans: rawSpans, across: keptLines)
            } else {
                spansByLine = Array(repeating: [], count: keptLines.count)
            }

            let fileLines = keptLines.enumerated().map { index, text in
                FileLine(number: index + 1, text: text, spans: spansByLine[index])
            }
            return .loaded(
                LoadedFile(
                    lines: fileLines,
                    totalLineCount: totalLineCount,
                    fileSize: fileSize,
                    fullText: fileSize <= maxCopyBytes ? decoded : nil,
                    displayText: displayText,
                    isTruncated: wasTruncated
                ))
        }.value
    }

    nonisolated private static func decodeUTF8(_ data: Data, allowTrailingCut: Bool) -> String? {
        if let string = String(data: data, encoding: .utf8) {
            return string
        }
        guard allowTrailingCut else { return nil }
        for trim in 1...min(3, data.count) {
            if let string = String(data: data.dropLast(trim), encoding: .utf8) {
                return string
            }
        }
        return nil
    }

    nonisolated private static func partition(spans: [OrbitCodeLanguage.Span], across lines: [String]) -> [[LineSpan]] {
        guard !spans.isEmpty else { return Array(repeating: [], count: lines.count) }
        var result: [[LineSpan]] = Array(repeating: [], count: lines.count)
        var spanIndex = 0
        var lineStart = 0
        for (index, line) in lines.enumerated() {
            let lineEnd = lineStart + line.utf16.count
            while spanIndex < spans.count {
                let span = spans[spanIndex]
                let spanStart = span.range.location
                let spanEnd = span.range.location + span.range.length
                if spanEnd <= lineStart {
                    spanIndex += 1
                    continue
                }
                if spanStart >= lineEnd {
                    break
                }
                let clippedStart = max(spanStart, lineStart)
                let clippedEnd = min(spanEnd, lineEnd)
                if clippedEnd > clippedStart {
                    result[index].append(
                        LineSpan(
                            token: span.token,
                            utf16Start: clippedStart - lineStart,
                            utf16Length: clippedEnd - clippedStart
                        ))
                }
                if spanEnd <= lineEnd {
                    spanIndex += 1
                } else {
                    break
                }
            }
            lineStart = lineEnd + 1
        }
        return result
    }
}

import AppKit
import OhmAgentRuntime
import SwiftUI
import UniformTypeIdentifiers

/// Ask / New Tab composer card, hybrid omnibox suggestion dropdown, `@tab` / attachment context pills,
/// and workspace / model / effort controls.
struct OrbitAskComposerView: View {
    // MARK: - Types

    private struct HybridOmniboxRow: Identifiable {
        enum Action {
            case ask
            case command(OrbitPaletteBrowserCommand)
            case navigation(OrbitPaletteNavigationAction)
        }

        let id: String
        let title: String
        let trailingLabel: String?
        let symbol: String
        let faviconData: Data?
        let isAsk: Bool
        let kind: PaletteRowKind?
        let action: Action

        var submitSymbol: String {
            switch action {
            case .ask: "arrow.up"
            case .command: "return"
            case .navigation(.copyText): "doc.on.doc"
            case .navigation(.openAddress), .navigation(.commitPick), .navigation(.commitDirect):
                kind == .search || kind == .searchSuggestion ? "magnifyingglass" : "arrow.up.right"
            case .navigation(.switchToTab), .navigation(.switchToSpace): "arrow.up.right"
            }
        }

        var submitAccessibilityLabel: String {
            switch action {
            case .ask: "Ask"
            case .command: "Run"
            case .navigation(.copyText): "Copy"
            case .navigation(.openAddress), .navigation(.commitPick), .navigation(.commitDirect):
                kind == .search || kind == .searchSuggestion ? "Search" : "Open"
            case .navigation(.switchToTab), .navigation(.switchToSpace): "Switch"
            }
        }

        static func command(_ command: OrbitPaletteBrowserCommand) -> Self {
            Self(
                id: command.id,
                title: command.title,
                trailingLabel: String(localized: "Command"),
                symbol: command.symbol,
                faviconData: nil,
                isAsk: false,
                kind: nil,
                action: .command(command)
            )
        }

        static func navigation(_ item: OrbitPaletteNavigationItem) -> Self {
            let trailing: String? =
                switch item.kind {
                case .openAddress: String(localized: "Open")
                case .search, .searchSuggestion: String(localized: "Search")
                default: item.subtitle
                }
            return Self(
                id: item.id,
                title: item.title,
                trailingLabel: trailing,
                symbol: item.symbol,
                faviconData: item.faviconData,
                isAsk: false,
                kind: item.kind,
                action: .navigation(item.action)
            )
        }
    }

    // MARK: - Variables

    let ask: AskSessionStore
    let model: BrowserRootModel?
    let thread: BrowserAskThread?
    let host: BrowserAskHost?
    let isUniversalNewTab: Bool
    let isDrawerPresented: Bool
    let isFullTab: Bool
    let showsFolderInHeader: Bool
    let readingWidth: CGFloat
    var isComposerFocused: FocusState<Bool>.Binding
    @Binding var chosen: [BrowserAskPageContext.Source]
    @Binding var sourceError: Bool
    @Binding var showsSourcePicker: Bool
    let onOpenSettings: ((BrowserSettingsDestination?) -> Void)?
    let currentThreadID: () -> UUID?
    let ensureActiveThread: () -> BrowserAskThread

    @Environment(\.colorScheme) private var colorScheme
    @State private var reading = false
    @State private var pendingImportCount = 0
    @State private var showsStop = false
    @State private var isDropTargeted = false
    @State private var changedSources: [String] = []
    @State private var searchEngine = OrbitPaletteSearchEngine()
    @State private var selectedHybridRowID: String?
    @State private var hoveredHybridRowID: String?
    @State private var hybridModeOverride: Bool?

    private var attachments: [BrowserAskAttachment] { ask.attachments(for: thread?.id) }
    private var draftText: String { ask.draft(for: thread?.id) }
    private var trimmedPrompt: String { draftText.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var draftBinding: Binding<String> {
        Binding(
            get: { ask.draft(for: thread?.id) },
            set: { ask.setDraft($0, for: thread?.id) }
        )
    }
    private var hasAskContext: Bool {
        !attachments.isEmpty || !chosen.isEmpty || ask.attachedPage(for: thread?.id) != nil
            || thread?.workspacePath != nil
    }
    private var isCommandQuery: Bool {
        isUniversalNewTab && OrbitNewTabOmniboxRouter.isCommandQuery(trimmedPrompt)
    }
    private var showsHybridResults: Bool { isUniversalNewTab && !trimmedPrompt.isEmpty }
    private var activeProviderAndModelTitle: (providerID: String?, symbol: String, modelLabel: String) {
        let providerID = thread?.providerID ?? ask.defaultProviderID
        let modelID = thread?.modelID ?? ask.defaultModelID
        let provider = ask.provider(providerID)
        let model = provider?.models.first { $0.id == modelID } ?? provider?.defaultModel
        return (provider?.id ?? providerID, provider?.symbol ?? "cpu", model?.title ?? provider?.title ?? "Ask")
    }
    private var openAttachablePages: [(id: UUID, title: String, context: BrowserAskPageContext)] {
        guard let model, !model.browser.isPrivateBrowsing, !model.selectedSpaceIsLocked,
            let space = model.browser.shownSpace
        else { return [] }
        return space.tabs.models.compactMap { tab in
            guard tab.nativeView == nil, !tab.isStartPage,
                let page = model.askPage(tab.id),
                let ctx = BrowserAskPageContext(page: page)
            else { return nil }
            return (tab.id, ctx.displayTitle.isEmpty ? tab.displayTitle : ctx.displayTitle, ctx)
        }
    }
    private var currentWebPageContext: BrowserAskPageContext? {
        guard let model, let tabID = model.browser.shownTab?.id, let page = model.askPage(tabID) else { return nil }
        return BrowserAskPageContext(page: page)
    }

    // MARK: - Body

    var body: some View {
        let rows = showsHybridResults ? hybridOmniboxRows : []
        let activeRow = highlightedHybridRow(in: rows)
        let sendEnabled = canSend(activeRow: activeRow)
        let activeMeta = rows.isEmpty ? nil : activeProviderAndModelTitle

        VStack(spacing: 6) {
            if let blocker = ask.blocker(in: thread), blocker != .checking {
                HStack(spacing: 8) {
                    Text(verbatim: blocker.guidance ?? blocker.title)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    if let onOpenSettings {
                        Button("Settings") { onOpenSettings(.ask) }
                            .buttonStyle(.plain)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.primary)
                    }
                }
                .frame(maxWidth: readingWidth)
            }

            activeContextStrip

            if let turn = thread?.turns.last, let sources = turn.attachedPage?.sources,
                thread?.hostDeviceID == nil, !turn.state.isRunning, chosen.isEmpty
            {
                comparisonStatus(sources, turn: turn).frame(maxWidth: readingWidth)
            }
            if sourceError { Text("A tab changed or is unavailable. Choose tabs again.").font(.caption) }
            if !attachments.isEmpty { attachmentStrip }

            VStack(alignment: .leading, spacing: 10) {
                TextField(
                    isUniversalNewTab
                        ? "Search, enter URL, or ask…"
                        : ((thread?.turns.isEmpty ?? true) ? "Ask anything…" : "Follow up…"),
                    text: draftBinding,
                    axis: .vertical
                )
                .textFieldStyle(.plain)
                .font(.system(size: OrbitTokens.prose))
                .frame(minWidth: 0, maxWidth: .infinity)
                .lineLimit(1...5)
                .focused(isComposerFocused)
                .onSubmit { submitOrStop(activeRow: activeRow) }
                .onKeyPress(.upArrow) { moveHybridSelection(by: -1) }
                .onKeyPress(.downArrow) { moveHybridSelection(by: 1) }
                .onKeyPress(.escape) {
                    guard (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() != true,
                        selectedHybridRowID != nil || hybridModeOverride != nil
                    else { return .ignored }
                    resetHybridSelection(clearOverride: true)
                    return .handled
                }
                .onKeyPress(.tab) {
                    guard showsHybridResults, !hasAskContext, !isCommandQuery,
                        (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() != true
                    else { return .ignored }
                    let currentIsAsk = highlightedHybridRow(in: hybridOmniboxRows)?.isAsk == true
                    hybridModeOverride = !currentIsAsk
                    selectedHybridRowID = nil
                    return .handled
                }

                if !rows.isEmpty, let meta = activeMeta {
                    hybridDropdown(rows: rows, activeRowID: activeRow?.id, meta: meta)
                }

                HStack(spacing: 8) {
                    if reading {
                        ProgressView().controlSize(.small)
                    } else if thread?.hostDeviceID == nil || thread?.workspacePath != nil {
                        addContextMenu
                    }
                    Spacer(minLength: 4)
                    if host?.isLocal != false { modelControls }
                    submitButton(activeRow: activeRow, sendEnabled: sendEnabled)
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 10)
            .frame(minWidth: 0, maxWidth: readingWidth)
            .background(
                colorScheme == .dark ? Color.primary.opacity(0.055) : Color(nsColor: .textBackgroundColor),
                in: RoundedRectangle(cornerRadius: isUniversalNewTab ? 18 : 16, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: isUniversalNewTab ? 18 : 16, style: .continuous)
                    .strokeBorder(
                        isDropTargeted
                            ? Color.accentColor.opacity(0.75)
                            : isComposerFocused.wrappedValue
                                ? OrbitTokens.windowSpecularRim(for: colorScheme)
                                : OrbitTokens.hairlineDivider(for: colorScheme),
                        lineWidth: isDropTargeted ? 1.5 : 0.5
                    )
                    .allowsHitTesting(false)
            }
            .onDrop(of: [.fileURL, .image], isTargeted: $isDropTargeted, perform: handleDrop)
            .shadow(
                color: OrbitTokens.webCardShadow(for: colorScheme),
                radius: isUniversalNewTab ? 14 : 8,
                x: 0,
                y: isUniversalNewTab ? 4 : 2
            )
            .background {
                if isComposerFocused.wrappedValue && thread?.hostDeviceID == nil {
                    Button("Paste", action: paste)
                        .keyboardShortcut("v", modifiers: .command)
                        .hidden()
                }
                if isComposerFocused.wrappedValue && thread?.isRunning == true {
                    Button("Stop") {
                        if let thread, let turn = thread.runningTurn { ask.stop(thread.id, turn: turn.id) }
                    }
                    .keyboardShortcut(".", modifiers: .command)
                    .hidden()
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 12)
        .frame(minWidth: 0, maxWidth: .infinity)
        .onChange(of: model?.chrome.startPageFocusRequest) { _, _ in
            guard isFullTab else { return }
            resetHybridSelection(clearOverride: true)
        }
        .onChange(of: draftText) { _, newValue in
            resetHybridSelection(clearOverride: newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            scheduleHybridSearch(for: newValue)
        }
        .onChange(of: hybridModeOverride) { _, _ in refreshHybridSearch() }
        .onChange(of: hasAskContext) { _, _ in refreshHybridSearch() }
        .onChange(of: model?.browser.shownSpace?.id) { _, _ in
            resetHybridSelection(clearOverride: false)
            refreshHybridSearch()
        }
        .onChange(of: thread?.id) { _, _ in
            resetHybridSelection(clearOverride: true)
            refreshHybridSearch()
        }
        .onChange(of: isUniversalNewTab, initial: true) { _, universal in
            if universal {
                scheduleHybridSearch(for: draftText)
            } else {
                searchEngine.clear()
                resetHybridSelection(clearOverride: true)
            }
        }
        .onDisappear { searchEngine.cancel() }
        .task(id: thread?.runningTurn?.id) {
            showsStop = false
            guard thread?.isRunning == true else { return }
            try? await Task.sleep(for: .milliseconds(350))
            showsStop = !Task.isCancelled
        }
    }

    // MARK: - Actions - Workspace & Context

    static func chooseWorkspaceFolder(
        currentPath: String?,
        originThreadID: UUID?,
        originHostDeviceID: UUID?,
        ask: AskSessionStore,
        currentThreadID: @escaping () -> UUID?,
        ensureThread: @escaping () -> BrowserAskThread
    ) {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Choose Workspace Folder")
        panel.prompt = String(localized: "Select Folder")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        if let currentPath { panel.directoryURL = URL(fileURLWithPath: currentPath, isDirectory: true) }
        let isOriginCurrent: @MainActor () -> Bool = {
            if let originThreadID {
                guard currentThreadID() == originThreadID,
                    let liveThread = ask.thread(originThreadID)
                else { return false }
                return liveThread.hostDeviceID == originHostDeviceID
            }
            return originHostDeviceID == nil && currentThreadID() == nil
        }
        let handleResponse: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            let selectedPath = url.path
            Task {
                guard await MainActor.run(body: isOriginCurrent) else { return }
                let approved = await OhmWorkspaceService().approveUserSelectedFolder(selectedPath)
                await MainActor.run {
                    guard let approved, isOriginCurrent() else { return }
                    let targetID: UUID
                    if let originThreadID {
                        targetID = originThreadID
                    } else {
                        let created = ensureThread()
                        guard created.hostDeviceID == nil else { return }
                        targetID = created.id
                    }
                    ask.setWorkspace(approved, for: targetID)
                }
            }
        }
        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: handleResponse)
        } else {
            panel.begin(completionHandler: handleResponse)
        }
    }

    nonisolated private static func writeTempAttachmentPNG(_ data: Data, named filename: String) -> URL? {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "Ohm Ask Attachments/\(UUID().uuidString)", directoryHint: .isDirectory)
        let file = folder.appending(path: filename)
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil,
            (try? data.write(to: file)) != nil
        else { return nil }
        return file
    }

    private func comparisonStatus(_ sources: [BrowserAskPageContext.Source], turn: BrowserAskTurn) -> some View {
        Group {
            if !changedSources.isEmpty {
                Label("Sources changed or unavailable", systemImage: "arrow.triangle.2.circlepath")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .help(changedSources.joined(separator: "\n"))
            } else {
                Color.clear.frame(height: 0)
            }
        }
        .task(id: [turn.id, model?.browser.shownTab?.id, isDrawerPresented ? thread?.id : nil]) {
            changedSources = []
            guard isDrawerPresented || isFullTab else { return }
            for source in sources {
                let current = await model?.readSources([source])?.first
                if Task.isCancelled { return }
                if current?.excerpt != source.excerpt { changedSources.append(source.title) }
            }
        }
    }

    /// Single `+` menu consolidating files, workspace folder, `@tab` context, and multi-tab comparison.
    private var addContextMenu: some View {
        let isLocal = thread?.hostDeviceID == nil
        let attached = ask.attachedPage(for: thread?.id)
        return Menu {
            Group {
                if isLocal {
                    Button(action: chooseAttachments) { Label("Attach Files…", systemImage: "paperclip") }
                    Button {
                        Self.chooseWorkspaceFolder(
                            currentPath: thread?.workspacePath,
                            originThreadID: thread?.id,
                            originHostDeviceID: thread?.hostDeviceID,
                            ask: ask,
                            currentThreadID: currentThreadID,
                            ensureThread: ensureActiveThread
                        )
                    } label: {
                        Label(
                            thread?.workspaceName == nil ? "Bind Workspace Folder…" : "Change Workspace Folder…",
                            systemImage: "folder.badge.plus")
                    }
                    if let path = thread?.workspacePath {
                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([
                                URL(fileURLWithPath: path, isDirectory: true)
                            ])
                        } label: {
                            Label("Reveal Folder in Finder", systemImage: "arrow.up.forward.square")
                        }
                        Button(role: .destructive) {
                            if let id = thread?.id { ask.setWorkspace(nil, for: id) }
                        } label: {
                            Label("Clear Workspace Folder", systemImage: "xmark.circle")
                        }
                    }
                    if let activePage = currentWebPageContext {
                        Divider()
                        Button {
                            ask.setAttachedPage(attached == nil ? activePage : nil, for: thread?.id)
                        } label: {
                            Label(
                                attached == nil ? "Attach Active Tab (@tab)" : "Detach Active Tab",
                                systemImage: attached == nil ? "globe" : "xmark.circle")
                        }
                    } else if !openAttachablePages.isEmpty {
                        Divider()
                        Menu {
                            Group {
                                if attached != nil {
                                    Button(role: .destructive) {
                                        ask.setAttachedPage(nil, for: thread?.id)
                                    } label: {
                                        Label("Detach Current Tab", systemImage: "xmark.circle")
                                    }
                                    Divider()
                                }
                                ForEach(openAttachablePages, id: \.id) { item in
                                    Button {
                                        ask.setAttachedPage(item.context, for: thread?.id)
                                    } label: {
                                        Label(
                                            item.title,
                                            systemImage: attached?.address == item.context.address
                                                ? "checkmark" : "globe")
                                    }
                                }
                            }
                            .labelStyle(.titleAndIcon)
                        } label: {
                            Label("Attach Tab (@tab)", systemImage: "globe")
                        }
                    }
                    if model != nil {
                        Button {
                            showsSourcePicker.toggle()
                        } label: {
                            Label("Compare Open Tabs…", systemImage: "rectangle.on.rectangle")
                        }
                    }
                } else if thread?.workspacePath != nil {
                    Button(role: .destructive) {
                        if let id = thread?.id { ask.setWorkspace(nil, for: id) }
                    } label: {
                        Label("Clear Workspace Folder", systemImage: "xmark.circle")
                    }
                }
            }
            .labelStyle(.titleAndIcon)
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 24)
                .contentShape(Circle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .disabled(reading || thread?.isRunning == true)
        .accessibilityLabel("Add Context")
        .help("Attach files, folder, or browser tab")
        .popover(isPresented: $showsSourcePicker, arrowEdge: .top) {
            sourcePickerPopover
                .orbitPopoverSurface(colorScheme: colorScheme)
        }
    }

    private var sourcePickerPopover: some View {
        let openSources = model?.browser.shownSpace?.tabs.models.compactMap { model?.askSource($0.id) } ?? []
        return VStack(alignment: .leading, spacing: 2) {
            if chosen.isEmpty, let turn = thread?.turns.last, !turn.state.isRunning,
                let sources = turn.attachedPage?.sources, !sources.isEmpty
            {
                Button {
                    chosen = sources
                    sourceError = false
                    showsSourcePicker = false
                    isComposerFocused.wrappedValue = true
                    if trimmedPrompt.isEmpty { ask.setDraft(turn.prompt, for: thread?.id) }
                } label: {
                    Label("Edit Compared Tabs", systemImage: "pencil").frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)

                Button {
                    chosen = sources
                    showsSourcePicker = false
                    ask.setDraft(turn.prompt, for: thread?.id)
                    submitAsk()
                } label: {
                    Label("Refresh Comparison", systemImage: "arrow.clockwise")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                .disabled(!trimmedPrompt.isEmpty || ask.sendBlocker(in: thread) != nil)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)

                Divider().padding(.vertical, 4)
            }

            if openSources.isEmpty {
                Text("No open web pages to compare")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
            } else {
                let sourceRows = VStack(alignment: .leading, spacing: 2) {
                    ForEach(openSources) { source in
                        let picked = chosen.contains { $0.id == source.id }
                        Button {
                            sourceError = false
                            if picked {
                                chosen.removeAll { $0.id == source.id }
                            } else if chosen.count < 6 {
                                chosen.append(source)
                            }
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: picked ? "checkmark" : "rectangle.on.rectangle")
                                    .font(.system(size: 11, weight: picked ? .semibold : .regular))
                                    .foregroundStyle(picked ? Color.accentColor : Color.secondary)
                                    .frame(width: 14)
                                Text(verbatim: source.title)
                                    .font(.system(size: 12.5))
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!picked && chosen.count >= 6)
                    }
                }
                ViewThatFits(in: .vertical) {
                    sourceRows
                    ScrollView { sourceRows }.frame(maxHeight: 220)
                }
            }

            if !chosen.isEmpty {
                Divider().padding(.vertical, 4)
                Button {
                    chosen = []
                    sourceError = false
                    showsSourcePicker = false
                } label: {
                    Label("Clear Tabs", systemImage: "xmark")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
            }
        }
        .font(.system(size: 12.5))
        .padding(8)
        .frame(width: 260)
    }

    /// Slim removable chips shown above the composer when a tab, comparison source, or workspace folder is attached.
    @ViewBuilder
    private var activeContextStrip: some View {
        let attachedPage = ask.attachedPage(for: thread?.id)
        let workspaceName = showsFolderInHeader ? nil : thread?.workspaceName
        if attachedPage != nil || workspaceName != nil || !chosen.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    if let workspaceName {
                        contextChip(
                            title: workspaceName,
                            weight: .medium,
                            maxWidth: 150,
                            fill: Color.primary.opacity(0.06),
                            leading: { Image(systemName: "folder.fill").font(.system(size: 10)) },
                            onRemove: thread?.isRunning != true
                                ? { if let id = thread?.id { ask.setWorkspace(nil, for: id) } } : nil
                        )
                    }
                    if let attachedPage {
                        contextChip(
                            title: attachedPage.displayTitle,
                            weight: .regular,
                            maxWidth: 180,
                            fill: Color.accentColor.opacity(0.10),
                            leading: {
                                Text("@tab")
                                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(Color.accentColor)
                            },
                            onRemove: { ask.setAttachedPage(nil, for: thread?.id) }
                        )
                    }
                    ForEach(chosen) { source in
                        Button {
                            chosen.removeAll { $0.id == source.id }
                            sourceError = false
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "globe").font(.system(size: 10))
                                Text(verbatim: source.title)
                                    .font(.system(size: 11.5))
                                    .lineLimit(1)
                                    .frame(maxWidth: 140)
                                Image(systemName: "xmark")
                                    .font(.system(size: 8.5, weight: .semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8)
                            .frame(height: 22)
                            .background(Color.primary.opacity(0.06), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(reading)
                        .accessibilityLabel("Remove \(source.title) from comparison")
                        .help("Remove from comparison without closing this tab")
                    }
                }
            }
            .frame(maxWidth: readingWidth)
        }
    }

    private func contextChip<Leading: View>(
        title: String,
        weight: Font.Weight,
        maxWidth: CGFloat,
        fill: Color,
        @ViewBuilder leading: () -> Leading,
        onRemove: (() -> Void)?
    ) -> some View {
        HStack(spacing: 4) {
            leading()
            Text(verbatim: title)
                .font(.system(size: 11.5, weight: weight))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: maxWidth)
            if let onRemove {
                Button(action: onRemove) {
                    Image(systemName: "xmark").font(.system(size: 8.5, weight: .semibold)).foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove \(title)")
            }
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 8)
        .frame(height: 22)
        .background(fill, in: Capsule())
    }

    private var attachmentStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(attachments) { file in
                    HStack(spacing: 4) {
                        Image(systemName: file.symbolName).font(.system(size: 10.5))
                        Text(verbatim: file.filename).lineLimit(1).truncationMode(.middle).frame(maxWidth: 160)
                        Button {
                            ask.setAttachments(attachments.filter { $0.id != file.id }, for: thread?.id)
                        } label: {
                            Image(systemName: "xmark").font(.system(size: 9, weight: .semibold))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.tertiary)
                        .accessibilityLabel("Remove \(file.filename)")
                    }
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.primary.opacity(0.06), in: Capsule())
                }
            }
        }
        .frame(maxWidth: readingWidth)
    }

    private func attach(_ urls: [URL], to threadID: UUID?) {
        let current = ask.attachments(for: threadID)
        let known = Set(current.map(\.path))
        let added = urls.filter { !known.contains($0.path) }.map { BrowserAskAttachment(fileURL: $0) }
        ask.setAttachments(current + added, for: threadID)
    }

    private func chooseAttachments() {
        let originThreadID = thread?.id
        let originHostDeviceID = thread?.hostDeviceID
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.prompt = String(localized: "Attach")
        let handleResponse: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK else { return }
            let urls = panel.urls
            Task { @MainActor in
                if let originThreadID {
                    guard currentThreadID() == originThreadID,
                        let liveThread = ask.thread(originThreadID),
                        liveThread.hostDeviceID == originHostDeviceID
                    else { return }
                    attach(urls, to: originThreadID)
                } else {
                    guard originHostDeviceID == nil, currentThreadID() == nil else { return }
                    attach(urls, to: nil)
                }
            }
        }
        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: handleResponse)
        } else {
            panel.begin(completionHandler: handleResponse)
        }
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        guard !reading, thread?.hostDeviceID == nil else { return false }
        let originThreadID = thread?.id
        let originHostDeviceID = thread?.hostDeviceID
        let originLastTurnID = thread?.turns.last?.id
        var handled = false
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                handled = true
                pendingImportCount += 1
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    let url: URL? =
                        (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
                        ?? (item as? URL)
                    Task { @MainActor in
                        defer { pendingImportCount = max(0, pendingImportCount - 1) }
                        guard let url, url.isFileURL else { return }
                        let liveID = currentThreadID()
                        let liveThread = liveID.flatMap { ask.thread($0) }
                        guard liveID == originThreadID, liveThread?.hostDeviceID == originHostDeviceID,
                            liveThread?.turns.last?.id == originLastTurnID
                        else { return }
                        attach([url], to: originThreadID)
                    }
                }
            } else if provider.canLoadObject(ofClass: NSImage.self) {
                handled = true
                pendingImportCount += 1
                provider.loadObject(ofClass: NSImage.self) { object, _ in
                    let file: URL?
                    if let image = object as? NSImage,
                        let tiff = image.tiffRepresentation,
                        let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
                    {
                        file = Self.writeTempAttachmentPNG(png, named: "Dropped Image.png")
                    } else {
                        file = nil
                    }
                    Task { @MainActor in
                        defer { pendingImportCount = max(0, pendingImportCount - 1) }
                        guard let file else { return }
                        let liveID = currentThreadID()
                        let liveThread = liveID.flatMap { ask.thread($0) }
                        guard liveID == originThreadID, liveThread?.hostDeviceID == originHostDeviceID,
                            liveThread?.turns.last?.id == originLastTurnID
                        else { return }
                        attach([file], to: originThreadID)
                    }
                }
            }
        }
        return handled
    }

    /// Pastes into the composer: copied Finder files and clipboard images become attachments;
    /// plain text falls through to AppKit's native `NSText.paste(_:)`.
    private func paste() {
        let board = NSPasteboard.general
        if let files = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
            as? [URL], !files.isEmpty
        {
            attach(files, to: thread?.id)
        } else if board.string(forType: .string) == nil,
            let image = board.data(forType: .png)
                ?? board.data(forType: .tiff).flatMap({
                    NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:])
                }),
            let file = Self.writeTempAttachmentPNG(image, named: "Pasted Image.png")
        {
            attach([file], to: thread?.id)
        } else {
            NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil)
        }
    }

    // MARK: - Actions - Hybrid Omnibox

    private var hybridOmniboxRows: [HybridOmniboxRow] {
        guard showsHybridResults else { return [] }
        let query = trimmedPrompt
        if isCommandQuery {
            guard let model else { return [] }
            let filter = String(query.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
            return OrbitPaletteBrowserCommands.matched(
                query: filter,
                allowAllWhenEmpty: true,
                model: model,
                activeWebPage: nil,
                onOpenSettings: onOpenSettings
            )
            .prefix(6)
            .map(HybridOmniboxRow.command)
        }
        let meta = activeProviderAndModelTitle
        let askRow = HybridOmniboxRow(
            id: "hybrid-ask",
            title: query,
            trailingLabel: "Ask · \(meta.modelLabel)",
            symbol: meta.symbol,
            faviconData: nil,
            isAsk: true,
            kind: nil,
            action: .ask
        )

        var navRows: [HybridOmniboxRow] = []
        if let model, searchEngine.lastQueryText == query {
            let favicons = model.browser.core.state.favicons
            for ranked in searchEngine.rankedRows {
                guard let mapped = OrbitPaletteNavigationItem.map(ranked, favicons: favicons, includeFolders: false)
                else { continue }
                if !navRows.contains(where: { $0.id == mapped.id }) { navRows.append(.navigation(mapped)) }
                if navRows.count >= 5 { break }
            }
        }

        if navRows.isEmpty {
            let isAddress = OrbitNewTabOmniboxRouter.looksLikeAddress(query)
            navRows.append(
                HybridOmniboxRow(
                    id: "hybrid-fallback-\(query)",
                    title: query,
                    trailingLabel: isAddress ? String(localized: "Open") : String(localized: "Search"),
                    symbol: isAddress ? "globe" : "magnifyingglass",
                    faviconData: nil,
                    isAsk: false,
                    kind: isAddress ? .openAddress : .search,
                    action: .navigation(.openAddress(query))
                )
            )
        }

        let preferAsk = OrbitNewTabOmniboxRouter.prefersAskByDefault(
            prompt: query,
            hasAskContext: hasAskContext,
            override: hybridModeOverride
        )
        if preferAsk { return [askRow] + Array(navRows.prefix(5)) }
        var rows = Array(navRows.prefix(5))
        rows.insert(askRow, at: min(1, rows.count))
        return Array(rows.prefix(6))
    }

    private func hybridDropdown(
        rows: [HybridOmniboxRow],
        activeRowID: String?,
        meta: (providerID: String?, symbol: String, modelLabel: String)
    ) -> some View {
        Group {
            Rectangle().fill(OrbitTokens.hairlineDivider(for: colorScheme)).frame(height: 0.5)
            VStack(spacing: 2) {
                ForEach(rows) { row in
                    let isSelected = row.id == activeRowID
                    let isHovered = hoveredHybridRowID == row.id
                    Button {
                        executeHybridRow(row)
                    } label: {
                        HStack(spacing: 9) {
                            Group {
                                if row.isAsk {
                                    OrbitProviderIcon(
                                        providerID: meta.providerID, fallbackSymbol: meta.symbol, size: 14)
                                } else if let data = row.faviconData,
                                    let nsImage = OrbitPaletteNavigationItem.faviconImage(for: data)
                                {
                                    Image(nsImage: nsImage)
                                        .resizable()
                                        .interpolation(.high)
                                        .aspectRatio(contentMode: .fit)
                                        .clipShape(RoundedRectangle(cornerRadius: 3.5, style: .continuous))
                                } else {
                                    Image(systemName: row.symbol)
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .frame(width: 16, height: 16)

                            Text(verbatim: row.title)
                                .font(.system(size: 13, weight: isSelected ? .medium : .regular))
                                .foregroundStyle(isSelected ? Color.primary : Color.primary.opacity(0.84))
                                .lineLimit(1)
                                .truncationMode(.tail)

                            Spacer(minLength: 8)

                            if let trailing = row.trailingLabel, !trailing.isEmpty {
                                Text(verbatim: trailing)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .frame(maxWidth: 160, alignment: .trailing)
                            }
                            if isSelected {
                                Text("↵").font(.system(size: 11, weight: .medium)).foregroundStyle(.tertiary)
                            }
                        }
                        .padding(.horizontal, 8)
                        .frame(height: 31)
                        .background {
                            if isSelected || isHovered {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(
                                        isSelected
                                            ? OrbitTokens.activeTabFill(for: colorScheme)
                                            : OrbitTokens.hoverFill(for: colorScheme)
                                    )
                            }
                        }
                        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .onHover { hovering in
                        hoveredHybridRowID =
                            hovering ? row.id : (hoveredHybridRowID == row.id ? nil : hoveredHybridRowID)
                    }
                }
            }
            Rectangle().fill(OrbitTokens.hairlineDivider(for: colorScheme)).frame(height: 0.5)
        }
    }

    private func highlightedHybridRow(in rows: [HybridOmniboxRow]) -> HybridOmniboxRow? {
        guard !rows.isEmpty else { return nil }
        return selectedHybridRowID.flatMap { id in rows.first { $0.id == id } } ?? rows[0]
    }

    private func moveHybridSelection(by delta: Int) -> KeyPress.Result {
        guard showsHybridResults, !draftText.contains("\n"),
            (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() != true
        else { return .ignored }
        let rows = hybridOmniboxRows
        guard !rows.isEmpty else { return .ignored }
        let current = selectedHybridRowID.flatMap { id in rows.firstIndex { $0.id == id } } ?? 0
        selectedHybridRowID = rows[(current + delta + rows.count) % rows.count].id
        return .handled
    }

    private func resetHybridSelection(clearOverride: Bool) {
        selectedHybridRowID = nil
        hoveredHybridRowID = nil
        if clearOverride { hybridModeOverride = nil }
    }

    private func refreshHybridSearch() {
        searchEngine.clear()
        scheduleHybridSearch(for: draftText)
    }

    private func scheduleHybridSearch(for text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isUniversalNewTab, !trimmed.isEmpty, !OrbitNewTabOmniboxRouter.isCommandQuery(trimmed),
            let model, let space = model.browser.shownSpace
        else {
            searchEngine.clear()
            return
        }
        let allowsRemote = OrbitNewTabOmniboxRouter.shouldFetchRemoteSuggestions(
            prompt: trimmed,
            hasAskContext: hasAskContext,
            override: hybridModeOverride,
            isPrivateSpace: model.browser.isPrivateBrowsing,
            coreAllowsSuggestions: space.settings.browsingPreferences.searchSuggestionsEnabled
        )
        let origin = PaletteOrigin(
            windowID: model.browser.windowID,
            spaceID: space.id,
            tabID: model.browser.shownTab?.id,
            pageID: nil,
            surface: .location
        )
        searchEngine.query(
            text: trimmed,
            origin: origin,
            core: model.browser.core,
            allowsCompletion: false,
            allowsRemoteSuggestions: allowsRemote
        )
    }

    private func executeHybridRow(_ row: HybridOmniboxRow) {
        switch row.action {
        case .ask: submitAsk()
        case .command(let command):
            ask.setDraft("", for: thread?.id)
            command.action()
        case .navigation(let action):
            if let model, action.execute(in: model, openInNewTab: false) { ask.setDraft("", for: thread?.id) }
        }
        resetHybridSelection(clearOverride: true)
    }

    // MARK: - Actions - Model Controls & Submit

    @ViewBuilder
    private var modelControls: some View {
        let providerID = thread?.providerID ?? ask.defaultProviderID
        let modelID = thread?.modelID ?? ask.defaultModelID
        let provider = ask.provider(providerID)
        let model = provider?.models.first { $0.id == modelID } ?? provider?.defaultModel
        let effortID = thread?.effortID ?? ask.defaultEffortID ?? model?.defaultEffortID
        let resolved = thread?.turns.last?.modelTitle
        let actual = model?.id == "default" ? provider?.models.first { $0.id == resolved } : nil
        let label = actual?.title ?? model?.title ?? provider?.title ?? "Model"

        HStack(spacing: 5) {
            Menu {
                Group {
                    ForEach(ask.providers) { p in
                        Section(p.title) {
                            if !p.isReady {
                                Label(p.readiness.title, systemImage: "exclamationmark.circle")
                            } else if p.id == "pi", p.models.count > 8 {
                                modelChoices(p.models.filter(\.isDefault), provider: p, selected: model?.id)
                                let groups = Dictionary(grouping: p.models.filter { !$0.isDefault }) {
                                    String($0.id.prefix { $0 != "/" })
                                }
                                ForEach(groups.keys.sorted(), id: \.self) { group in
                                    Menu {
                                        modelChoices(groups[group] ?? [], provider: p, selected: model?.id)
                                            .labelStyle(.titleAndIcon)
                                    } label: {
                                        Label(group, systemImage: "folder")
                                    }
                                }
                            } else {
                                modelChoices(p.models, provider: p, selected: model?.id)
                            }
                        }
                    }
                    Divider()
                    Button {
                        Task { await ask.refreshProviders() }
                    } label: {
                        Label("Refresh Agents", systemImage: "arrow.clockwise")
                    }
                    if let onOpenSettings {
                        Button {
                            onOpenSettings(.ask)
                        } label: {
                            Label("Providers Settings…", systemImage: "gearshape")
                        }
                    }
                }
                .labelStyle(.titleAndIcon)
            } label: {
                HStack(spacing: 5) {
                    OrbitProviderIcon(
                        providerID: provider?.id ?? providerID, fallbackSymbol: provider?.symbol ?? "cpu", size: 14)
                    Text(verbatim: label).foregroundStyle(.primary.opacity(0.86))
                    Image(systemName: "chevron.down").font(.system(size: 8.5, weight: .semibold)).foregroundStyle(
                        .tertiary)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(.plain)
            .help("Change model")
            .accessibilityLabel("Model: \(label)")

            if let provider, provider.isReady, let model, model.efforts.count > 1,
                let effort = model.efforts.first(where: { $0.id == effortID })
            {
                Menu {
                    ForEach(model.efforts) { level in
                        Button {
                            ask.setModel(
                                providerID: provider.id, modelID: model.id, effortID: level.id,
                                for: ensureActiveThread().id)
                        } label: {
                            Label(
                                level.title,
                                systemImage: level.id == effort.id ? "checkmark" : "gauge.with.dots.needle.50percent")
                        }
                    }
                    .labelStyle(.titleAndIcon)
                } label: {
                    Text(verbatim: effort.title)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.visible)
                .foregroundStyle(.secondary)
                .fixedSize()
                .help("Change reasoning effort")
                .accessibilityLabel("Reasoning effort: \(effort.title)")
            }
        }
        .font(.system(size: 12, weight: .medium))
        .lineLimit(1)
        .disabled(thread?.isRunning == true)
    }

    private func modelChoices(_ models: [BrowserAskModel], provider: BrowserAskProvider, selected: String?) -> some View
    {
        ForEach(models) { model in
            let isChosen = provider.id == (thread?.providerID ?? ask.defaultProviderID) && model.id == selected
            Button {
                let active = ensureActiveThread()
                let effort = active.effortID.flatMap { id in model.efforts.first { $0.id == id } }
                ask.setModel(
                    providerID: provider.id, modelID: model.id,
                    effortID: effort?.id ?? model.defaultEffortID, for: active.id)
            } label: {
                if isChosen {
                    Label(model.title, systemImage: "checkmark")
                } else {
                    Label {
                        Text(verbatim: model.title)
                    } icon: {
                        OrbitProviderIcon.menuImage(providerID: provider.id, fallbackSymbol: provider.symbol, size: 14)
                    }
                }
            }
        }
    }

    private func submitButton(activeRow: HybridOmniboxRow?, sendEnabled: Bool) -> some View {
        let isStop = thread?.isRunning == true && trimmedPrompt.isEmpty && chosen.isEmpty && showsStop
        return Button {
            submitOrStop(activeRow: activeRow)
        } label: {
            Image(systemName: isStop ? "stop.fill" : (activeRow?.submitSymbol ?? "arrow.up"))
                .font(.system(size: isStop ? 9 : 11.5, weight: .semibold))
                .foregroundStyle(isStop || sendEnabled ? Color(nsColor: .textBackgroundColor) : .secondary)
                .frame(width: 26, height: 26)
                .background(
                    isStop || sendEnabled ? Color.primary : Color.primary.opacity(0.07),
                    in: Circle()
                )
        }
        .buttonStyle(.plain)
        .disabled(!(sendEnabled || isStop))
        .accessibilityLabel(isStop ? "Stop" : (activeRow?.submitAccessibilityLabel ?? "Send"))
    }

    private func canSend(activeRow: HybridOmniboxRow?) -> Bool {
        if isCommandQuery { return activeRow != nil }
        if let row = activeRow, !row.isAsk { return true }
        return (!trimmedPrompt.isEmpty || !chosen.isEmpty || !attachments.isEmpty) && !reading
            && ask.sendBlocker(in: thread) == nil
    }

    private func submitOrStop(activeRow: HybridOmniboxRow?) {
        if thread?.isRunning == true, trimmedPrompt.isEmpty, chosen.isEmpty {
            if let thread, let turn = thread.runningTurn { ask.stop(thread.id, turn: turn.id) }
            return
        }
        if let row = activeRow {
            executeHybridRow(row)
            return
        }
        if isCommandQuery { return }
        submitAsk()
    }

    private func submitAsk() {
        guard
            (!trimmedPrompt.isEmpty || !chosen.isEmpty || !attachments.isEmpty) && !reading
                && pendingImportCount == 0 && ask.sendBlocker(in: thread) == nil
        else { return }
        let pendingID = thread?.id
        let typedPrompt = trimmedPrompt
        let files = attachments
        let active = ensureActiveThread()
        let suggested =
            chosen.isEmpty
            ? String(localized: "What’s in the attached files?")
            : chosen.count == 1
                ? String(localized: "What matters on this page?")
                : String(localized: "Compare these tabs. What matters most?")
        let prompt = typedPrompt.isEmpty ? suggested : typedPrompt
        let picks = chosen
        let last = active.turns.last?.id
        let draft = typedPrompt
        let page = ask.attachedPage(for: active.id)
        guard !picks.isEmpty else {
            ask.send(prompt, in: active.id, page: page, attachments: files)
            ask.setDraft("", for: active.id)
            ask.setAttachments([], for: pendingID)
            return
        }
        reading = true
        Task { @MainActor in
            defer { reading = false }
            guard active.hostDeviceID == nil, let sources = await model?.readSources(picks) else {
                sourceError = true
                return
            }
            let liveThread = currentThreadID().flatMap { ask.thread($0) }
            let liveDraft = ask.draft(for: active.id).trimmingCharacters(in: .whitespacesAndNewlines)
            guard liveThread?.id == active.id, liveThread?.hostDeviceID == nil,
                liveThread?.turns.last?.id == last, draft == liveDraft, chosen == picks
            else {
                sourceError = true
                return
            }
            let quote = page ?? active.turns.last?.attachedPage
            var context =
                quote.flatMap { $0.selection != nil ? $0 : nil } ?? BrowserAskPageContext(link: nil, title: "")
            context.sources = sources
            ask.send(prompt, in: active.id, page: context, attachments: files)
            ask.setDraft("", for: active.id)
            ask.setAttachments([], for: pendingID)
            chosen = []
            sourceError = false
        }
    }
}

/// Quiet host switcher rendered ONLY when at least one linked Mac is online via Device Link.
struct OrbitAskHostMenu: View {
    // MARK: - Variables

    let ask: AskSessionStore
    let selectedHostID: UUID?
    var isDisabled: Bool = false
    let onSelect: (UUID?) -> Void

    private var selectedHost: BrowserAskHost? {
        ask.hosts.first { $0.id == selectedHostID } ?? ask.hosts.first
    }

    // MARK: - Body

    var body: some View {
        Menu {
            ForEach(ask.hosts) { candidate in
                Button {
                    onSelect(candidate.id)
                } label: {
                    Label(
                        candidate.isLocal
                            ? candidate.name : "\(candidate.name)\(candidate.isReachable ? "" : " (Offline)")",
                        systemImage: candidate.id == selectedHost?.id ? "checkmark" : candidate.symbol
                    )
                }
                .disabled(!candidate.isReachable && candidate.id != selectedHost?.id)
            }
            .labelStyle(.titleAndIcon)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: selectedHost?.symbol ?? "desktopcomputer").font(.system(size: 10.5))
                Text(verbatim: selectedHost?.name ?? "This Mac").font(.system(size: 11.5)).lineLimit(1)
            }
            .foregroundStyle(.secondary)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(isDisabled)
    }
}

// MARK: - Hybrid New Tab Omnibox Routing

enum OrbitNewTabOmniboxRouter {
    // MARK: - Static Variables

    private static let maxSearchOnlyLength = 80
    private static let askLeadWords: Set<String> = [
        "what", "whats", "what's", "why", "how", "who", "when", "where", "which",
        "can", "could", "would", "should", "is", "are", "do", "does", "did",
        "explain", "summarize", "compare", "write", "draft", "make", "create",
        "build", "chart", "plot", "graph", "help", "find", "show", "tell",
        "give", "list", "analyze", "debug", "fix", "check", "translate", "rewrite",
    ]

    // MARK: - Actions - Routing

    static func isCommandQuery(_ query: String) -> Bool {
        query.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix(">")
    }

    static func looksLikeAddress(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace) else { return false }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://")
            || lower == "localhost" || lower.hasPrefix("localhost:") || lower.hasPrefix("localhost/")
            || lower.hasPrefix("127.0.0.1")
        {
            return true
        }
        guard trimmed.contains("."), !trimmed.hasPrefix("."), !trimmed.hasSuffix("."), !trimmed.contains("..") else {
            return false
        }
        let hostAndPort = trimmed.split(separator: "/", maxSplits: 1).first.map(String.init) ?? trimmed
        let host = hostAndPort.split(separator: ":", maxSplits: 1).first.map(String.init) ?? hostAndPort
        let tld = host.split(separator: ".").last.map(String.init) ?? ""
        return tld.count >= 2 && tld.allSatisfy(\.isLetter)
    }

    /// Single source of truth for whether remote OpenSearch suggestions may be queried.
    /// Ambiguous or default-mode drafts never leave the device: remote suggestions require
    /// explicit Search mode (`override == false`), a non-private Space, no Ask context,
    /// single-line input, and core permission.
    static func shouldFetchRemoteSuggestions(
        prompt: String,
        hasAskContext: Bool,
        override: Bool?,
        isPrivateSpace: Bool,
        coreAllowsSuggestions: Bool = true
    ) -> Bool {
        guard override == false, !isPrivateSpace, !hasAskContext, coreAllowsSuggestions else { return false }
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isCommandQuery(trimmed), !trimmed.contains(where: \.isNewline),
            trimmed.count <= maxSearchOnlyLength, !looksLikeAddress(trimmed)
        else { return false }
        return true
    }

    /// Computes whether Return routes to Ask by default purely from the prompt, attached
    /// context, and explicit mode override so async suggestions never shift the Return target.
    static func prefersAskByDefault(prompt: String, hasAskContext: Bool, override: Bool?) -> Bool {
        if isCommandQuery(prompt) { return false }
        if hasAskContext { return true }
        if let override { return override }
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if trimmed.contains(where: \.isNewline) { return true }
        if looksLikeAddress(trimmed) { return false }
        if trimmed.count > maxSearchOnlyLength { return true }
        if trimmed.contains("?") { return true }
        let words = trimmed.split(whereSeparator: \.isWhitespace)
        if words.count >= 4 { return true }
        if words.count >= 2, let first = words.first {
            let lead = String(first).lowercased().trimmingCharacters(in: .punctuationCharacters)
            if askLeadWords.contains(lead) { return true }
        }
        return false
    }
}

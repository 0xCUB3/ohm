import AppKit
import OhmAgentRuntime
import SwiftUI
import UniformTypeIdentifiers

/// Ask-only composer card, `>` for browser commands, `@` for tabs, chips for the page and everything attached,
/// and workspace / model / effort controls.
struct OrbitAskComposerView: View {
    // MARK: - Static Variables

    private static let suggestionRowHeight: CGFloat = 32
    private static let composerFontSize: CGFloat = 14
    private static let minimumComposerTextHeight: CGFloat = 38
    /// Pasted text longer than this, in characters or lines, becomes a file.
    private static let longPaste = (characters: 4000, lines: 80)
    private static let composerCornerRadius: CGFloat = 16

    // MARK: - Types

    private typealias ModelSelection = (
        providerID: String?, provider: BrowserAskProvider?, model: BrowserAskModel?, symbol: String, modelLabel: String
    )

    /// One thing the next prompt goes with.
    fileprivate struct ContextChip: Identifiable {
        enum Icon {
            case symbol(String)
            case tab(TabStateModel)
        }

        let id: String
        let title: String
        var site = ""
        let icon: Icon
        var truncation = Text.TruncationMode.middle
        let remove: (() -> Void)?

        var isPage: Bool { if case .tab = icon { true } else { false } }
    }

    // MARK: - Variables

    let ask: AskSessionStore
    let model: BrowserRootModel?
    let thread: BrowserAskThread?
    let host: BrowserAskHost?
    let isFullTab: Bool
    var isVisible: Bool = true
    let readingWidth: CGFloat
    var dropdownMaxHeight: CGFloat = 240
    var presentsCommandListBelow: Bool = false
    let focusRequest: Int
    @Binding var isComposerFocused: Bool
    let onOpenSettings: ((BrowserSettingsDestination?) -> Void)?
    let onCloseDrawer: (() -> Void)?
    let currentThreadID: () -> UUID?
    let ensureActiveThread: () -> BrowserAskThread

    @State private var pendingImportCount = 0
    @State private var showsStop = false
    @State private var isDropTargeted = false
    @State private var selectedRowID: String?
    @State private var suggestionsDismissed = false
    @State private var caret = 0
    /// The earlier prompt the field shows, counted from the newest.
    @State private var recalledPrompt: Int?
    /// The chip the arrows reached, which Backspace removes.
    @State private var selectedChipID: String?
    @State private var composerCardHeight: CGFloat = 0

    private var attachments: [BrowserAskAttachment] { ask.attachments(for: thread?.id) }
    private var draftText: String { ask.draft(for: thread?.id) }
    private var trimmedPrompt: String { draftText.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var draftBinding: Binding<String> {
        Binding(
            get: { ask.draft(for: thread?.id) },
            set: { ask.setDraft($0, for: thread?.id) }
        )
    }
    /// The insertion point, which the text may have been cut short of since, as when it is sent.
    private var caretOffset: Int { min(caret, draftText.utf16.count) }
    private var isCommandQuery: Bool {
        trimmedPrompt.hasPrefix(">")
    }
    private var showsSuggestions: Bool {
        (isCommandQuery || mention != nil) && !suggestionsDismissed && isComposerFocused
    }
    /// The word after the `@` the caret ends, which looks for a tab to attach.
    private var mention: (range: Range<String.Index>, query: String)? {
        let text = draftText
        let end = String.Index(utf16Offset: caretOffset, in: text)
        let start = text[..<end].lastIndex(where: \.isWhitespace).map(text.index(after:)) ?? text.startIndex
        guard start < end, text[start] == "@" else { return nil }
        return (start..<end, String(text[text.index(after: start)..<end]))
    }
    private var targetHostID: UUID? { host?.id }
    private var hostProviders: [BrowserAskProvider] { ask.providers(for: targetHostID) }
    private var resolvedModelSelection: ModelSelection {
        let defaults = ask.defaultSelection(for: targetHostID)
        let pid = thread?.providerID ?? defaults.providerID
        let mid = thread?.modelID ?? defaults.modelID
        let provider =
            ask.provider(pid, for: targetHostID) ?? hostProviders.first(where: \.isReady) ?? hostProviders.first
        let model = provider?.models.first { $0.id == mid } ?? provider?.defaultModel
        return (
            provider?.id ?? pid, provider, model, provider?.symbol ?? "cpu", model?.title ?? provider?.title ?? "Ask"
        )
    }
    private var composerPlaceholder: String {
        if !(thread?.turns.isEmpty ?? true) {
            return String(localized: "Follow up…")
        }
        if let host, !host.isLocal {
            return String(localized: "Ask \(host.name)…")
        }
        return String(localized: "Ask anything, @ for tabs")
    }
    /// The tab whose page goes with the next prompt, always shown as a chip: the one the chat works in, or in the
    /// panel, before a chat has one, the tab on screen.
    private var pageTab: TabStateModel? {
        guard let model, !ask.omitsPage(for: thread?.id), ask.attachedPagesByThreadID[thread?.id] == nil else {
            return nil
        }
        let takenOut = ask.takenOut(of: thread?.id).tabIDs
        if let thread, !thread.turns.isEmpty, let tab = thread.boundTabID.flatMap(model.askTab),
            !takenOut.contains(tab.id)
        {
            return tab
        }
        // A chat of one Space never takes up another Space's page by itself.
        guard thread?.spaceID == nil || thread?.spaceID == model.browser.shownSpace?.id else { return nil }
        return shownWebTab.flatMap { takenOut.contains($0.id) ? nil : $0 }
    }
    private var pageTabID: UUID? { ask.attachedPage(for: thread?.id)?.tabID ?? pageTab?.id }
    /// The tabs attached beside that page, which one of them may have become since.
    private var attachedTabs: [TabStateModel] {
        let page = pageTabID
        return ask.attachedTabs(for: thread?.id).compactMap { $0 == page ? nil : model?.askTab($0) }
    }
    /// The page beside the panel. A full Ask tab has none.
    private var shownWebTab: TabStateModel? {
        isFullTab ? nil : model?.browser.shownTab.flatMap { model?.askTab($0.id) }
    }
    private var suggestionRows: [OrbitOmniboxRow] {
        isCommandQuery ? commandRows : mention.map { tabRows(matching: $0.query) } ?? []
    }
    /// The shown Space's tabs beside the page the prompt goes with already.
    private var attachableTabs: [TabStateModel] {
        guard let model, !model.browser.isPrivateBrowsing, !model.selectedSpaceIsLocked else { return [] }
        let page = pageTabID
        // An agent's own tabs are its work, not something to hand it, though one on screen still shows as the page.
        return (model.browser.shownSpace?.tabs.models ?? []).filter {
            $0.id != page && $0.placement.isPersons && model.askTab($0.id) != nil
        }
    }
    private func tabRows(matching query: String) -> [OrbitOmniboxRow] {
        let tabs = Set(attachableTabs.map(\.id)).subtracting(ask.attachedTabs(for: thread?.id))
        guard let model, !tabs.isEmpty else { return [] }
        return model.askTabs(matching: query).compactMap { item in
            guard case .switchToTab(let id) = item.action, tabs.contains(id) else { return nil }
            return OrbitOmniboxRow(navigation: item)
        }
    }
    private var commandRows: [OrbitOmniboxRow] {
        guard isCommandQuery, let model else { return [] }
        let filter = String(trimmedPrompt.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
        return OrbitPaletteBrowserCommands.matched(
            query: filter,
            allowAllWhenEmpty: true,
            model: model,
            activeWebPage: nil,
            onOpenSettings: onOpenSettings
        )
        .map { OrbitOmniboxRow(command: $0, showsCommandSubtitle: true) }
    }

    // MARK: - Body

    var body: some View {
        let rows = suggestionRows
        let commandRow = isCommandQuery ? highlightedRow(in: rows) : nil
        let sendEnabled = isCommandQuery ? commandRow != nil : canSubmitAsk
        let cardShape = RoundedRectangle(cornerRadius: Self.composerCornerRadius, style: .continuous)

        VStack(spacing: 6) {
            if let blocker = ask.blocker(in: thread), blocker != .checking {
                HStack(spacing: 8) {
                    Text(verbatim: blocker.guidance ?? blocker.title)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    if let onOpenSettings {
                        Button("Settings…") {
                            OrbitSettingsWindowController.shared.focusProvider(resolvedModelSelection.providerID)
                            onOpenSettings(.ask)
                        }
                        .controlSize(.small)
                    }
                }
                .frame(maxWidth: readingWidth)
            }

            if let silence = targetHostID.flatMap({ ask.silence(of: $0) }) {
                Text(verbatim: silence)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: readingWidth, alignment: .leading)
            }

            if let thread {
                OrbitAskQueuedFollowUpsStrip(ask: ask, threadID: thread.id) {
                    model?.browser.isPrivateBrowsing != true && model?.selectedSpaceIsLocked != true
                        && self.thread?.id == thread.id
                }
                .frame(maxWidth: readingWidth)
            }

            VStack(alignment: .leading, spacing: 8) {
                contextChipRow
                OrbitAskComposerTextView(
                    text: draftBinding,
                    caret: $caret,
                    placeholder: composerPlaceholder,
                    fontSize: Self.composerFontSize,
                    focusRequest: focusRequest,
                    isFocused: $isComposerFocused,
                    isVisible: isVisible,
                    minHeight: Self.minimumComposerTextHeight,
                    onSubmit: { steer in
                        if thread?.isRunning == true, trimmedPrompt.isEmpty, attachments.isEmpty { return }
                        let row = showsSuggestions || isCommandQuery ? highlightedRow(in: suggestionRows) : nil
                        submitOrStop(activeRow: row, steer: steer)
                    },
                    onEscape: handleEscape,
                    onKey: handleKey,
                    onPaste: {
                        guard thread?.hostDeviceID == nil else { return false }
                        return pasteAttachmentIfAvailable()
                    }
                )
                .frame(minWidth: 0, maxWidth: .infinity)

                HStack(spacing: 8) {
                    if thread?.hostDeviceID == nil || thread?.workspacePath != nil {
                        addContextMenu
                        if thread?.hostDeviceID == nil {
                            OrbitAskPermissionMenu(ask: ask)
                        }
                    }
                    Spacer(minLength: 4)
                    modelControls
                    submitButton(activeRow: commandRow, sendEnabled: sendEnabled)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 8)
            .frame(minWidth: 0, maxWidth: readingWidth)
            .background {
                cardShape.fill(Color(nsColor: .textBackgroundColor))
                    .shadow(color: .black.opacity(0.08), radius: 6, y: 2)
            }
            .overlay {
                cardShape
                    .strokeBorder(
                        isDropTargeted ? Color.accentColor : Color.primary.opacity(0.16),
                        lineWidth: isDropTargeted ? 2 : 1
                    )
                    .allowsHitTesting(false)
            }
            .onDrop(of: [.fileURL, .image], isTargeted: $isDropTargeted, perform: handleDrop)
            .onGeometryChange(for: CGFloat.self) {
                $0.size.height
            } action: {
                composerCardHeight = $0
            }
            .overlay(alignment: presentsCommandListBelow ? .top : .bottom) {
                if showsSuggestions, !rows.isEmpty, composerCardHeight > 0 {
                    let meta = resolvedModelSelection
                    let dropdownShape = RoundedRectangle(cornerRadius: 16, style: .continuous)
                    OrbitOmniboxSuggestionList(
                        rows: rows,
                        selectedID: $selectedRowID,
                        rowHeight: Self.suggestionRowHeight,
                        horizontalPadding: 8,
                        cornerRadius: 10,
                        maxHeight: dropdownMaxHeight,
                        showsReturnGlyph: true,
                        onSelect: { executeRow($0) }
                    ) {
                        OrbitProviderIcon(providerID: meta.providerID, fallbackSymbol: meta.symbol, size: 14)
                    }
                    .frame(maxWidth: readingWidth)
                    .clipShape(dropdownShape)
                    .background { Color.clear.orbitFloatingSurface(in: dropdownShape, prominence: nil) }
                    .offset(y: presentsCommandListBelow ? (composerCardHeight + 6) : -(composerCardHeight + 6))
                    .transition(.opacity)
                }
            }
            .zIndex(1)

            if ask.hosts.count > 1 {
                HStack(spacing: 8) {
                    OrbitAskHostMenu(
                        ask: ask,
                        selectedHostID: thread?.hostDeviceID,
                        isDisabled: thread?.isRunning == true
                    ) { hostID in
                        ask.setHost(hostID, for: ensureActiveThread().id)
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: readingWidth)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 10)
        .frame(minWidth: 0, maxWidth: .infinity)
        .onChange(of: draftText) { _, _ in
            // Escape holds for the rest of the word it was pressed in.
            suggestionsDismissed = suggestionsDismissed && mention != nil
            selectedRowID = nil
            selectedChipID = nil
        }
        .onChange(of: isComposerFocused) { _, focused in
            if focused {
                suggestionsDismissed = false
                scheduleComposerPrewarm()
            }
        }
        .onChange(of: model?.browser.shownSpace?.id) { _, _ in
            selectedRowID = nil
            ask.cancelScheduledPrewarm(clearDraftReservation: true)
        }
        .onChange(of: model?.selectedSpaceIsLocked) { _, isLocked in
            if isLocked == true {
                ask.cancelScheduledPrewarm(clearDraftReservation: true)
            }
        }
        .onChange(of: model?.browser.isPrivateBrowsing) { _, isPrivate in
            if isPrivate == true {
                ask.cancelScheduledPrewarm(clearDraftReservation: true)
            }
        }
        .onChange(of: thread?.id) { _, _ in
            selectedRowID = nil
            selectedChipID = nil
            if isVisible, thread?.hostDeviceID == nil {
                scheduleComposerPrewarm()
            }
        }
        .onDisappear {
            ask.cancelScheduledPrewarm()
        }
        .task(id: isFullTab || isVisible ? targetHostID : nil) {
            if let targetHostID { await ask.keepRemoteProvidersFresh(for: targetHostID) }
        }
        .task(id: thread?.runningTurn?.id) {
            showsStop = false
            guard thread?.isRunning == true else { return }
            try? await Task.sleep(for: .milliseconds(350))
            showsStop = !Task.isCancelled
        }
    }

    // MARK: - Actions - Workspace & Context

    static func pickLocalFolder(
        startingAt currentPath: String? = nil,
        completion: @escaping (String) -> Void
    ) {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Choose Project Folder")
        panel.prompt = String(localized: "Select Folder")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        if let currentPath, !currentPath.isEmpty {
            panel.directoryURL = URL(fileURLWithPath: currentPath, isDirectory: true)
        }
        let handler: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            completion(url.path)
        }
        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: handler)
        } else {
            panel.begin(completionHandler: handler)
        }
    }

    static func chooseWorkspaceFolder(
        currentPath: String?,
        originThreadID: UUID?,
        originHostDeviceID: UUID?,
        ask: AskSessionStore,
        currentThreadID: @escaping () -> UUID?,
        ensureThread: @escaping () -> BrowserAskThread
    ) {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Choose Project Folder")
        panel.prompt = String(localized: "Select Folder")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        if let currentPath { panel.directoryURL = URL(fileURLWithPath: currentPath, isDirectory: true) }
        presentOpenPanel(
            panel, originThreadID: originThreadID, originHostDeviceID: originHostDeviceID,
            ask: ask, currentThreadID: currentThreadID
        ) { urls, isOriginCurrent in
            guard let selectedPath = urls.first?.path else { return }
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
    }

    private static func presentOpenPanel(
        _ panel: NSOpenPanel,
        originThreadID: UUID?,
        originHostDeviceID: UUID?,
        ask: AskSessionStore,
        currentThreadID: @escaping () -> UUID?,
        onOK: @escaping ([URL], @escaping @MainActor () -> Bool) -> Void
    ) {
        let isOriginCurrent: @MainActor () -> Bool = {
            guard let originThreadID else { return originHostDeviceID == nil && currentThreadID() == nil }
            guard let liveThread = ask.thread(originThreadID) else { return false }
            return currentThreadID() == originThreadID && liveThread.hostDeviceID == originHostDeviceID
        }
        let handler: (NSApplication.ModalResponse) -> Void = { response in
            if response == .OK { onOK(panel.urls, isOriginCurrent) }
        }
        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: handler)
        } else {
            panel.begin(completionHandler: handler)
        }
    }

    nonisolated private static func writeTempAttachment(_ data: Data, named filename: String) -> URL? {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "Ohm Ask Attachments/\(UUID().uuidString)", directoryHint: .isDirectory)
        let file = folder.appending(path: filename)
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else {
            return nil
        }
        guard (try? data.write(to: file)) != nil else {
            try? FileManager.default.removeItem(at: folder)
            return nil
        }
        return file
    }

    /// Single `+` menu consolidating files, workspace folder, and current page context.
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
                            thread?.workspaceName == nil ? "Choose Project Folder…" : "Change Project Folder…",
                            systemImage: "folder.badge.plus")
                    }
                    .disabled(thread?.isRunning == true)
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
                            Label("Clear Project Folder", systemImage: "xmark.circle")
                        }
                        .disabled(thread?.isRunning == true)
                    }
                    if let shownWebTab {
                        let isAttached = (attached?.tabID ?? pageTab?.id) == shownWebTab.id
                        Divider()
                        Button {
                            if isAttached { removePage() } else { attachPage(of: shownWebTab) }
                        } label: {
                            Label(
                                isAttached ? "Detach Current Page" : "Attach Current Page",
                                systemImage: isAttached ? "xmark.circle" : "doc.text")
                        }
                    }
                    let tabs = attachableTabs
                    if !tabs.isEmpty {
                        let attachedTabs = ask.attachedTabs(for: thread?.id)
                        Menu {
                            ForEach(tabs, id: \.id) { tab in
                                Button(
                                    tab.displayTitle, systemImage: attachedTabs.contains(tab.id) ? "checkmark" : "globe"
                                ) { toggleTab(tab.id) }
                            }
                            .labelStyle(.titleAndIcon)
                        } label: {
                            Label("Attach Tab", systemImage: "square.on.square")
                        }
                    }
                } else if thread?.workspacePath != nil {
                    Button(role: .destructive) {
                        if let id = thread?.id { ask.setWorkspace(nil, for: id) }
                    } label: {
                        Label("Clear Project Folder", systemImage: "xmark.circle")
                    }
                    .disabled(thread?.isRunning == true)
                }
            }
            .labelStyle(.titleAndIcon)
        } label: {
            Label("Add Context", systemImage: "plus").labelStyle(.iconOnly)
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Add Context")
        .help("Attach files, folder, or current page")
    }

    /// Everything the next prompt goes with, in the order the arrows go through it.
    private var contextChips: [ContextChip] {
        let id = thread?.id
        var chips: [ContextChip] = []
        if let name = thread?.workspaceName {
            chips.append(
                ContextChip(
                    id: "folder", title: name, icon: .symbol("folder"),
                    remove: thread?.isRunning != true ? { if let id { ask.setWorkspace(nil, for: id) } } : nil))
        }
        if let pageTab {
            chips.append(ContextChip(page: pageTab, title: pageTab.displayTitle, remove: removePage))
        } else if let page = ask.attachedPage(for: id) {
            if let quote = page.selection {
                chips.append(
                    ContextChip(
                        id: "passage", title: quote.split(whereSeparator: \.isWhitespace).joined(separator: " "),
                        icon: .symbol("text.quote"), truncation: .tail,
                        remove: { ask.setAttachedPage(nil, for: id) }))
            } else if let tab = page.tabID.flatMap({ model?.askTab($0) }) {
                chips.append(ContextChip(page: tab, title: page.displayTitle, remove: removePage))
            } else {
                chips.append(
                    ContextChip(
                        id: "page", title: page.displayTitle, icon: .symbol("doc.text"), remove: removePage))
            }
        }
        for tab in attachedTabs {
            chips.append(ContextChip(page: tab, title: tab.displayTitle) { toggleTab(tab.id) })
        }
        for file in attachments {
            chips.append(
                ContextChip(id: file.id.uuidString, title: file.filename, icon: .symbol(file.symbolName)) {
                    ask.setAttachments(attachments.filter { $0.id != file.id }, for: id)
                })
        }
        return chips
    }

    @ViewBuilder
    private var contextChipRow: some View {
        let chips = contextChips
        if !chips.isEmpty {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) { ForEach(chips) { chipView($0) } }
                }
                .onChange(of: selectedChipID) { _, id in if let id { proxy.scrollTo(id) } }
            }
        }
    }

    private func chipView(_ chip: ContextChip) -> some View {
        let isSelected = chip.id == selectedChipID
        return HStack(spacing: 4) {
            HStack(spacing: 4) {
                switch chip.icon {
                case .symbol(let name): Image(systemName: name)
                case .tab(let tab):
                    if let favicons = model?.browser.core.state.favicons {
                        OrbitTabFaviconView(tab: tab, favicons: favicons, size: 14, cornerRadius: 3)
                    }
                }
                Text(verbatim: chip.title)
                    .truncationMode(chip.truncation)
                    .foregroundStyle(chip.site.isEmpty && !isSelected ? .secondary : .primary)
                if !chip.site.isEmpty { Text(verbatim: chip.site).layoutPriority(1) }
            }
            .lineLimit(1)
            .frame(maxWidth: chip.site.isEmpty ? 180 : 240)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            if let remove = chip.remove {
                Button(action: remove) {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove \(chip.title)")
            }
        }
        .font(.subheadline)
        .foregroundStyle(isSelected ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
        .padding(.horizontal, 8)
        .frame(height: 22)
        .background(isSelected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.fill.tertiary), in: Capsule())
        .help(chip.isPage ? "Ask can see this page" : "")
        .id(chip.id)
    }

    /// Takes the page out of this chat, which then says nothing about it until it is attached again.
    private func removePage() {
        let tabID = pageTabID
        ask.setAttachedPage(nil, for: thread?.id)
        ask.setOmitsPage(
            true, tabID: tabID, address: tabID.flatMap { model?.askPageContext($0)?.address }, for: thread?.id)
    }

    private func attachPage(of tab: TabStateModel) {
        ask.setAttachedPage(nil, for: thread?.id)
        ask.setOmitsPage(
            false, tabID: tab.id, address: model?.askPageContext(tab.id)?.address, for: thread?.id)
        if pageTab?.id != tab.id { ask.setAttachedPage(model?.askPageContext(tab.id), for: thread?.id) }
    }

    private func toggleTab(_ id: UUID) {
        let tabs = ask.attachedTabs(for: thread?.id)
        ask.setAttachedTabs(tabs.contains(id) ? tabs.filter { $0 != id } : tabs + [id], for: thread?.id)
    }

    private func attach(_ urls: [URL], to threadID: UUID?) {
        let current = ask.attachments(for: threadID)
        let known = Set(current.map(\.path))
        let added = urls.filter { !known.contains($0.path) }.map { BrowserAskAttachment(fileURL: $0) }
        ask.setAttachments(current + added, for: threadID)
    }

    private func chooseAttachments() {
        let originThreadID = thread?.id
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.prompt = String(localized: "Attach")
        Self.presentOpenPanel(
            panel, originThreadID: originThreadID, originHostDeviceID: thread?.hostDeviceID,
            ask: ask, currentThreadID: currentThreadID
        ) { urls, isOriginCurrent in
            Task { @MainActor in
                if isOriginCurrent() { attach(urls, to: originThreadID) }
            }
        }
    }

    private func makeAttachmentImportFinisher() -> @MainActor (URL?, Bool) -> Void {
        let origin = (
            id: thread?.id,
            host: thread?.hostDeviceID,
            lastTurn: thread?.turns.last?.id,
            spaceID: thread?.spaceID ?? model?.browser.shownSpace?.id
        )
        return { url, isTemporary in
            var adopted = false
            defer {
                pendingImportCount = max(0, pendingImportCount - 1)
                if !adopted, isTemporary, let url, url.isFileURL {
                    try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
                }
            }
            guard let url, url.isFileURL else { return }
            guard model?.selectedSpaceIsLocked != true else { return }
            let liveID = currentThreadID()
            let liveThread = liveID.flatMap { ask.thread($0) }
            let liveSpaceID = liveThread?.spaceID ?? model?.browser.shownSpace?.id
            guard liveID == origin.id,
                liveThread?.hostDeviceID == origin.host,
                liveThread?.turns.last?.id == origin.lastTurn,
                liveSpaceID == origin.spaceID
            else { return }
            attach([url], to: origin.id)
            adopted = ask.attachments(for: origin.id).contains { $0.path == url.path }
        }
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        guard thread?.hostDeviceID == nil else { return false }
        let finish = makeAttachmentImportFinisher()
        var handled = false
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                handled = true
                pendingImportCount += 1
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    let url = (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) } ?? (item as? URL)
                    Task { @MainActor in finish(url, false) }
                }
            } else if provider.canLoadObject(ofClass: NSImage.self) {
                handled = true
                pendingImportCount += 1
                provider.loadObject(ofClass: NSImage.self) { object, _ in
                    let file = (object as? NSImage)?.tiffRepresentation
                        .flatMap { NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) }
                        .flatMap { Self.writeTempAttachment($0, named: "Dropped Image.png") }
                    Task { @MainActor in finish(file, true) }
                }
            }
        }
        return handled
    }

    /// Intercepts copied Finder files, clipboard images and long text as attachments; returns `false` so
    /// other text falls through to AppKit's native `NSTextView.paste(_:)`. Paste and Match Style keeps any text.
    private func pasteAttachmentIfAvailable() -> Bool {
        let board = NSPasteboard.general
        if let files = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
            as? [URL], !files.isEmpty
        {
            attach(files, to: thread?.id)
            return true
        }
        if let text = board.string(forType: .string) {
            guard text.count > Self.longPaste.characters || text.split(separator: "\n").count > Self.longPaste.lines,
                let file = Self.writeTempAttachment(Data(text.utf8), named: String(localized: "Pasted Text") + ".txt")
            else { return false }
            attach([file], to: thread?.id)
            return true
        } else {
            let pngData = board.data(forType: .png)
            let tiffData = pngData == nil ? board.data(forType: .tiff) : nil
            if pngData != nil || tiffData != nil {
                pendingImportCount += 1
                let finish = makeAttachmentImportFinisher()
                Task.detached(priority: .userInitiated) {
                    let data =
                        pngData
                        ?? tiffData.flatMap { NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) }
                    let file = data.flatMap { Self.writeTempAttachment($0, named: "Pasted Image.png") }
                    await MainActor.run { finish(file, true) }
                }
                return true
            }
        }
        return false
    }

    // MARK: - Actions - Commands & Keyboard

    private func highlightedRow(in rows: [OrbitOmniboxRow]) -> OrbitOmniboxRow? {
        guard let activeID = OrbitOmniboxRow.resolvedSelectedID(selectedRowID, in: rows) else { return nil }
        return rows.first { $0.id == activeID }
    }

    private func handleKey(_ key: OrbitAskComposerTextView.Key) -> Bool {
        switch key {
        case .up, .down:
            return moveSuggestion(by: key == .up ? -1 : 1) || recallPrompt(older: key == .up)
        case .left:
            return caretOffset == 0 && selectChip(by: -1)
        case .right:
            return selectedChipID != nil && selectChip(by: 1)
        case .delete:
            guard caretOffset == 0 else { return false }
            guard let chip = contextChips.first(where: { $0.id == selectedChipID }) else { return selectChip(by: -1) }
            selectedChipID = nil
            chip.remove?()
            return true
        }
    }

    private func moveSuggestion(by delta: Int) -> Bool {
        guard showsSuggestions else { return false }
        let rows = suggestionRows
        guard !rows.isEmpty else { return false }
        selectedRowID = OrbitOmniboxRow.moveSelection(selectedRowID, by: delta, in: rows)
        return true
    }

    /// Goes to the chip beside the selected one, or from the text to the last, and back to the text past the last.
    private func selectChip(by step: Int) -> Bool {
        let chips = contextChips
        guard !chips.isEmpty else { return false }
        let current = chips.firstIndex { $0.id == selectedChipID } ?? chips.count
        let next = max(0, current + step)
        selectedChipID = chips.indices.contains(next) ? chips[next].id : nil
        return true
    }

    private func handleEscape() -> Bool {
        if selectedChipID != nil {
            selectedChipID = nil
            return true
        }
        if showsSuggestions, !suggestionRows.isEmpty {
            suggestionsDismissed = true
            selectedRowID = nil
            return true
        }
        if let thread, let turn = thread.runningTurn, trimmedPrompt.isEmpty {
            ask.stop(thread.id, turn: turn.id)
            return true
        }
        if !isFullTab, let onCloseDrawer {
            onCloseDrawer()
            return true
        }
        isComposerFocused = false
        return true
    }

    /// What the person asked before, newest first: in this chat, or in the Space's chats before this one has any.
    private var earlierPrompts: [String] {
        var turns = thread?.turns ?? []
        if turns.isEmpty, let model, let spaceID = model.browser.shownSpace?.id {
            turns = ask.chats(
                in: spaceID, isSpaceLocked: model.lockedSpaceIDs.contains,
                spaceIDForTab: ask.spaceIDForTab ?? { _ in nil }
            )
            .flatMap(\.turns).sorted { $0.startedAt < $1.startedAt }
        }
        var seen = Set<String>()
        return turns.reversed().map(\.displayPrompt).filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// Goes to an older prompt, or back to a newer one and in the end the empty field, as a shell does. It never
    /// replaces anything the person typed.
    private func recallPrompt(older: Bool) -> Bool {
        let prompts = earlierPrompts
        let length = draftText.utf16.count
        let shown = recalledPrompt.flatMap { prompts.indices.contains($0) && prompts[$0] == draftText ? $0 : nil }
        guard shown == nil ? draftText.isEmpty && older : caret == 0 || caret == length else { return false }
        let next = (shown ?? -1) + (older ? 1 : -1)
        guard next < prompts.count else { return shown != nil }
        let prompt = next < 0 ? "" : prompts[next]
        recalledPrompt = next < 0 ? nil : next
        caret = prompt.utf16.count
        ask.setDraft(prompt, for: thread?.id)
        return true
    }

    private func executeRow(_ row: OrbitOmniboxRow) {
        selectedRowID = nil
        switch row.action {
        case .command(let command):
            ask.setDraft("", for: thread?.id)
            command.action()
        case .navigation(.switchToTab(let id)):
            guard let mention else { return }
            var text = draftText
            caret = text.utf16.distance(from: text.startIndex, to: mention.range.lowerBound)
            text.removeSubrange(mention.range)
            ask.setDraft(text, for: thread?.id)
            if !ask.attachedTabs(for: thread?.id).contains(id) { toggleTab(id) }
        case .ask, .navigation:
            break
        }
    }

    // MARK: - Actions - Model Controls & Submit

    @ViewBuilder
    private var modelControls: some View {
        let providers = hostProviders
        let defaults = ask.defaultSelection(for: targetHostID)
        let selection = resolvedModelSelection
        let providerID = selection.providerID
        let provider = selection.provider
        let model = selection.model
        let effortID = thread?.effortID ?? defaults.effortID ?? model?.defaultEffortID
        let resolved = thread?.turns.last?.modelTitle
        let actual = model?.id == "default" ? provider?.models.first { $0.id == resolved } : nil
        let label = actual?.title ?? model?.title ?? provider?.title ?? "Model"
        let activeEffort =
            (provider?.isReady == true && (model?.efforts.count ?? 0) > 1)
            ? (model?.efforts.first(where: { $0.id == effortID }) ?? model?.efforts.first)
            : nil
        let accessibilitySummary =
            if let activeEffort {
                String(localized: "Model: \(label), effort: \(activeEffort.title)")
            } else {
                String(localized: "Model: \(label)")
            }

        if let remoteHostID = targetHostID, providers.isEmpty {
            if ask.refreshingRemoteHosts.contains(remoteHostID) {
                HStack(spacing: 5) {
                    OrbitQuietProgressRing(size: 12)
                    Text("Loading models…")
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
            } else {
                Button("Refresh Models", systemImage: "arrow.clockwise") {
                    Task { await ask.refreshRemoteProviders(for: remoteHostID, forceRefresh: true) }
                }
                .buttonStyle(.borderless)
            }
        } else {
            OrbitAskModelMenu(
                providers: providers,
                selectedProvider: provider,
                selectedModel: model,
                selectedEffort: activeEffort,
                isRefreshing: targetHostID.map(ask.refreshingRemoteHosts.contains) ?? ask.isRefreshingProviders,
                onSelect: { provider, model, effort in
                    guard canChangeModel else { return }
                    ask.setModel(
                        providerID: provider.id, modelID: model.id, effortID: effort, for: ensureActiveThread().id)
                },
                onRefresh: {
                    Task {
                        if let targetHostID {
                            await ask.refreshRemoteProviders(for: targetHostID, forceRefresh: true)
                        } else {
                            await ask.refreshProviders()
                        }
                    }
                },
                onOpenSettings: onOpenSettings.map { open in
                    { providerID in
                        if let providerID { OrbitSettingsWindowController.shared.focusProvider(providerID) }
                        open(.ask)
                    }
                },
                canSignIn: targetHostID == nil
            ) {
                Label {
                    Text(verbatim: [label, activeEffort?.title].compactMap { $0 }.joined(separator: " · "))
                } icon: {
                    OrbitProviderIcon.menuImage(providerID: providerID, fallbackSymbol: selection.symbol)
                }
                .labelStyle(.titleAndIcon)
            }
            // A reply keeps the model it started with, so the choice is for the next message.
            .help(thread?.isRunning == true ? "Change model for your next message" : "Change model or effort")
            .accessibilityLabel(accessibilitySummary)
            .accessibilityIdentifier("orbit-ask-model-picker")
        }
    }

    private var canChangeModel: Bool {
        model?.selectedSpaceIsLocked != true && model?.browser.isPrivateBrowsing != true
    }

    @ViewBuilder
    private func submitButton(activeRow: OrbitOmniboxRow?, sendEnabled: Bool) -> some View {
        let isRunning = thread?.isRunning == true
        let hasContent = !trimmedPrompt.isEmpty || !attachments.isEmpty
        let isStop = isRunning && !hasContent && showsStop
        let showQueueAndSteer = isRunning && !isCommandQuery && !isStop && hasContent

        HStack(spacing: 6) {
            if showQueueAndSteer {
                Button("Steer now", systemImage: "arrow.turn.up.right") { submitOrStop(activeRow: nil, steer: true) }
                    .buttonStyle(.bordered)
                    .disabled(!sendEnabled)
                    .help("Steer current turn (⌘Return)")
            }

            if isStop {
                Button("Stop", systemImage: "stop.fill") { submitOrStop(activeRow: nil, steer: false) }
                    .buttonStyle(.bordered)
                    .help("Stop (Esc)")
            } else if sendEnabled {
                sendButton(activeRow: activeRow, queues: showQueueAndSteer).buttonStyle(.borderedProminent)
            } else {
                // A disabled prominent button keeps its accent, which reads as ready.
                sendButton(activeRow: activeRow, queues: showQueueAndSteer).buttonStyle(.bordered).disabled(true)
            }
        }
        .labelStyle(.iconOnly)
        .fontWeight(.semibold)
        .buttonBorderShape(.circle)
        .controlSize(.large)
    }

    private func sendButton(activeRow: OrbitOmniboxRow?, queues: Bool) -> some View {
        Button {
            submitOrStop(activeRow: activeRow, steer: false)
        } label: {
            Image(systemName: queues ? "text.append" : activeRow?.submitSymbol ?? "arrow.up")
        }
        .accessibilityLabel(queues ? "Queue follow-up" : (activeRow?.submitAccessibilityLabel ?? "Send"))
        .help(queues ? "Queue follow-up (Return) · Steer now (⌘Return)" : "Send (Return)")
    }

    private var canSubmitAsk: Bool {
        !isCommandQuery && (!trimmedPrompt.isEmpty || !attachments.isEmpty)
            && ask.sendBlocker(in: thread) == nil
    }

    private func submitOrStop(activeRow: OrbitOmniboxRow?, steer: Bool) {
        if thread?.isRunning == true, trimmedPrompt.isEmpty, attachments.isEmpty {
            if let thread, let turn = thread.runningTurn { ask.stop(thread.id, turn: turn.id) }
            return
        }
        if let row = activeRow {
            executeRow(row)
            return
        }
        guard canSubmitAsk else { return }
        submitAsk(steer: steer)
    }

    private func scheduleComposerPrewarm() {
        guard let model, !model.browser.isPrivateBrowsing, !model.selectedSpaceIsLocked,
            thread?.hostDeviceID == nil, isFullTab || isVisible
        else {
            ask.cancelScheduledPrewarm(
                clearDraftReservation: model?.browser.isPrivateBrowsing == true || model?.selectedSpaceIsLocked == true)
            return
        }
        ask.schedulePrewarm(
            threadID: thread?.id,
            spaceID: thread?.spaceID ?? model.browser.shownSpace?.id,
            isPrivateSpace: model.browser.isPrivateBrowsing,
            isSpaceLocked: model.selectedSpaceIsLocked)
    }

    private func submitAsk(steer: Bool = false) {
        guard canSubmitAsk,
            pendingImportCount == 0,
            !ask.hasLockedAttachedPage(for: thread?.id)
        else { return }
        let pendingID = thread?.id
        let typedPrompt = trimmedPrompt
        let files = attachments
        let pageTab = pageTab
        let tabs = attachedTabs.compactMap { model?.askAttachedTab($0.id) }
        let active = ensureActiveThread()
        let prompt = typedPrompt.isEmpty ? String(localized: "What’s in the attached files?") : typedPrompt
        // The chat's own tab already goes with every prompt on this Mac. Any other page is named here, and in the
        // panel becomes the chat's own.
        let isOwnTab = !active.turns.isEmpty && pageTab?.id == active.boundTabID && active.hostDeviceID == nil
        var page = ask.attachedPage(for: active.id)
        if page == nil, !isOwnTab || !tabs.isEmpty { page = pageTab.flatMap { model?.askPageContext($0.id) } }
        if !tabs.isEmpty {
            page = page ?? BrowserAskPageContext(link: nil, title: "")
            page?.sources = tabs
        }
        let boundTabID = isFullTab || active.isRunning || page?.selection != nil ? nil : page?.tabID
        if ask.submit(
            prompt: prompt, steer: steer, in: active.id, page: page, attachments: files, boundTabID: boundTabID,
            spaceID: active.spaceID == nil ? page?.spaceID : nil)
        {
            ask.setDraft("", for: active.id)
            ask.setAttachments([], for: pendingID)
        }
    }
}

extension OrbitAskComposerView.ContextChip {
    /// A page Ask can see, by its icon, title and site.
    @MainActor fileprivate init(page tab: TabStateModel, title: String, remove: @escaping () -> Void) {
        let site = OrbitPaletteNavigationItem.stripWWW(tab.address?.host() ?? "")
        self.init(id: tab.id.uuidString, title: title, site: site == title ? "" : site, icon: .tab(tab), remove: remove)
    }
}

// MARK: - Model & Effort Menu

/// A native menu with a section per provider, as Safari's own pickers are menus. Typing selects a
/// model, and a provider with a long list groups it by vendor.
private struct OrbitAskModelMenu<Title: View>: View {
    // MARK: - Types

    private struct Choice: Hashable {
        let providerID: String
        let modelID: String
    }

    // MARK: - Static Variables

    private static var longListCount: Int { 8 }

    // MARK: - Variables

    let providers: [BrowserAskProvider]
    let selectedProvider: BrowserAskProvider?
    let selectedModel: BrowserAskModel?
    let selectedEffort: BrowserAskEffort?
    let isRefreshing: Bool
    let onSelect: (BrowserAskProvider, BrowserAskModel, String?) -> Void
    let onRefresh: () -> Void
    let onOpenSettings: ((String?) -> Void)?
    /// Only this Mac's providers can sign in from here.
    let canSignIn: Bool
    @ViewBuilder let title: () -> Title

    private var choice: Binding<Choice?> {
        Binding(
            get: {
                guard let selectedProvider, let selectedModel else { return nil }
                return Choice(providerID: selectedProvider.id, modelID: selectedModel.id)
            },
            set: { next in
                guard let provider = providers.first(where: { $0.id == next?.providerID }),
                    let model = provider.models.first(where: { $0.id == next?.modelID })
                else { return }
                let keepsEffort = model.efforts.contains { $0.id == selectedEffort?.id }
                onSelect(provider, model, keepsEffort ? selectedEffort?.id : model.defaultEffortID)
            }
        )
    }

    // MARK: - Body

    var body: some View {
        Menu {
            Group {
                ForEach(providers) { provider in
                    if provider.isReady {
                        models(of: provider)
                    } else {
                        Section(provider.title) {
                            Button(
                                canSignIn ? "Sign In…" : provider.readiness.title, systemImage: "person.crop.circle"
                            ) {
                                onOpenSettings?(provider.id)
                            }
                            .disabled(!canSignIn || onOpenSettings == nil)
                        }
                    }
                }
                if let selectedProvider, let selectedModel, let selectedEffort {
                    Divider()
                    Picker(
                        "Effort", systemImage: "gauge.with.dots.needle.50percent",
                        selection: Binding(
                            get: { selectedEffort.id }, set: { onSelect(selectedProvider, selectedModel, $0) })
                    ) {
                        ForEach(selectedModel.efforts) { Text(verbatim: $0.title).tag($0.id) }
                    }
                    .pickerStyle(.menu)
                }
                Divider()
                Button("Refresh Agents", systemImage: "arrow.clockwise", action: onRefresh).disabled(isRefreshing)
                if let onOpenSettings {
                    Button("Ask Settings…", systemImage: "gearshape") { onOpenSettings(nil) }
                }
            }
            .labelStyle(.titleAndIcon)
        } label: {
            title()
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .fixedSize()
    }

    @ViewBuilder
    private func models(of provider: BrowserAskProvider) -> some View {
        if provider.models.count > Self.longListCount {
            let vendors = Dictionary(grouping: provider.models.filter { !$0.isDefault }) { model in
                model.id.split(separator: "/", maxSplits: 1).first.map(String.init) ?? provider.title
            }
            picker(provider, models: provider.models.filter(\.isDefault))
            ForEach(vendors.keys.sorted(), id: \.self) { vendor in
                Menu(vendor, systemImage: "folder") {
                    picker(
                        provider,
                        models: (vendors[vendor] ?? []).sorted {
                            $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
                        }
                    )
                    .labelStyle(.titleAndIcon)
                }
            }
        } else {
            picker(provider, models: provider.models)
        }
    }

    /// An inline picker heads its own section with its title and marks the choice.
    private func picker(_ provider: BrowserAskProvider, models: [BrowserAskModel]) -> some View {
        Picker(provider.title, selection: choice) {
            ForEach(models) { model in
                Label {
                    Text(verbatim: model.title)
                } icon: {
                    OrbitProviderIcon.menuImage(providerID: provider.id, fallbackSymbol: provider.symbol)
                }
                .tag(Choice?.some(Choice(providerID: provider.id, modelID: model.id)))
            }
        }
        .pickerStyle(.inline)
    }
}

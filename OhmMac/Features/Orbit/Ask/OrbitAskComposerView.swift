import AppKit
import OhmAgentRuntime
import SwiftUI
import UniformTypeIdentifiers

/// Ask-only composer card, `>` browser command dropdown, current page / attachment context pills,
/// and workspace / model / effort controls.
struct OrbitAskComposerView: View {
    // MARK: - Static Variables

    private static let commandDropdownRowHeight: CGFloat = 32
    private static let composerFontSize: CGFloat = 14
    private static let minimumComposerTextHeight: CGFloat = 38
    private static let composerCornerRadius: CGFloat = 16

    // MARK: - Types

    private typealias ModelSelection = (
        providerID: String?, provider: BrowserAskProvider?, model: BrowserAskModel?, symbol: String, modelLabel: String
    )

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
    @State private var selectedCommandRowID: String?
    @State private var commandDropdownDismissed = false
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
    private var isCommandQuery: Bool {
        trimmedPrompt.hasPrefix(">")
    }
    private var showsCommandDropdown: Bool {
        isCommandQuery && !commandDropdownDismissed && isComposerFocused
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
        return String(localized: "Ask anything…")
    }
    private var openAttachablePages: [(id: UUID, title: String, context: BrowserAskPageContext)] {
        guard let model, !model.browser.isPrivateBrowsing, !model.selectedSpaceIsLocked,
            let space = model.browser.shownSpace
        else { return [] }
        return space.tabs.models.compactMap { tab in
            guard tab.nativeView == nil, !tab.isStartPage, tab.placement.isPersons,
                let page = model.askPage(tab.id),
                let ctx = BrowserAskPageContext(page: page)
            else { return nil }
            return (tab.id, ctx.displayTitle.isEmpty ? tab.displayTitle : ctx.displayTitle, ctx)
        }
    }
    /// The tab whose page goes with the next prompt, always shown as a chip: the one the chat works in, or in the
    /// panel, before a chat has one, the tab on screen.
    private var pageTab: TabStateModel? {
        guard let model, !ask.omitsPage(for: thread?.id), ask.attachedPagesByThreadID[thread?.id] == nil else {
            return nil
        }
        if let thread, !thread.turns.isEmpty, let tab = thread.boundTabID.flatMap(model.askTab) { return tab }
        // A chat of one Space never takes up another Space's page by itself.
        guard thread?.spaceID == nil || thread?.spaceID == model.browser.shownSpace?.id else { return nil }
        return shownWebTab
    }
    /// The page beside the panel. A full Ask tab has none.
    private var shownWebTab: TabStateModel? {
        isFullTab ? nil : model?.browser.shownTab.flatMap { model?.askTab($0.id) }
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
        let rows = commandRows
        let activeRow = highlightedCommandRow(in: rows)
        let sendEnabled = isCommandQuery ? activeRow != nil : canSubmitAsk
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
                mergedContextChipRow
                OrbitAskComposerTextView(
                    text: draftBinding,
                    placeholder: composerPlaceholder,
                    fontSize: Self.composerFontSize,
                    focusRequest: focusRequest,
                    isFocused: $isComposerFocused,
                    isVisible: isVisible,
                    minHeight: Self.minimumComposerTextHeight,
                    onSubmit: { steer in
                        if thread?.isRunning == true, trimmedPrompt.isEmpty, attachments.isEmpty { return }
                        submitOrStop(activeRow: activeRow, steer: steer)
                    },
                    onEscape: handleEscape,
                    onMoveUp: { moveCommandSelection(by: -1) },
                    onMoveDown: { moveCommandSelection(by: 1) },
                    onRecallLastPrompt: recallLastUserPrompt,
                    onPaste: {
                        guard thread?.hostDeviceID == nil else { return false }
                        return pasteAttachmentIfAvailable()
                    }
                )
                .frame(minWidth: 0, maxWidth: .infinity)

                HStack(spacing: 8) {
                    if thread?.hostDeviceID == nil || thread?.workspacePath != nil {
                        addContextMenu
                    }
                    Spacer(minLength: 4)
                    modelControls
                    submitButton(activeRow: activeRow, sendEnabled: sendEnabled)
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
                if showsCommandDropdown, !rows.isEmpty, composerCardHeight > 0 {
                    let meta = resolvedModelSelection
                    let dropdownShape = RoundedRectangle(cornerRadius: 16, style: .continuous)
                    OrbitOmniboxSuggestionList(
                        rows: rows,
                        selectedID: $selectedCommandRowID,
                        rowHeight: Self.commandDropdownRowHeight,
                        horizontalPadding: 8,
                        cornerRadius: 10,
                        maxHeight: dropdownMaxHeight,
                        showsReturnGlyph: true,
                        onSelect: { executeCommandRow($0) }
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
            commandDropdownDismissed = false
            selectedCommandRowID = nil
        }
        .onChange(of: isComposerFocused) { _, focused in
            if focused {
                commandDropdownDismissed = false
                scheduleComposerPrewarm()
            }
        }
        .onChange(of: model?.browser.shownSpace?.id) { _, _ in
            selectedCommandRowID = nil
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
            selectedCommandRowID = nil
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

    nonisolated private static func writeTempAttachmentPNG(_ data: Data, named filename: String) -> URL? {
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
                    } else if !openAttachablePages.isEmpty {
                        Divider()
                        Menu {
                            Group {
                                if attached != nil {
                                    Button(role: .destructive) {
                                        ask.setAttachedPage(nil, for: thread?.id)
                                    } label: {
                                        Label("Detach Current Page", systemImage: "xmark.circle")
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
                                                ? "checkmark" : "doc.text")
                                    }
                                }
                            }
                            .labelStyle(.titleAndIcon)
                        } label: {
                            Label("Attach Current Page", systemImage: "doc.text")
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

    @ViewBuilder
    private var mergedContextChipRow: some View {
        let attachedPage = ask.attachedPage(for: thread?.id)
        let workspaceName = thread?.workspaceName
        let pageTab = pageTab
        if attachedPage != nil || pageTab != nil || workspaceName != nil || !attachments.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    if let workspaceName {
                        contextChip(
                            title: workspaceName,
                            symbol: "folder",
                            maxWidth: 150,
                            onRemove: thread?.isRunning != true
                                ? { if let id = thread?.id { ask.setWorkspace(nil, for: id) } } : nil
                        )
                    }
                    if let pageTab {
                        pageChip(pageTab, title: pageTab.displayTitle, onRemove: removePage)
                    } else if let attachedPage, attachedPage.selection == nil,
                        let tab = attachedPage.tabID.flatMap({ model?.askTab($0) })
                    {
                        pageChip(tab, title: attachedPage.displayTitle, onRemove: removePage)
                    } else if let attachedPage {
                        contextChip(
                            title: attachedPage.selection.map {
                                $0.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                            } ?? attachedPage.displayTitle,
                            symbol: attachedPage.selection == nil ? "doc.text" : "text.quote",
                            maxWidth: 180,
                            truncation: attachedPage.selection == nil ? .middle : .tail,
                            onRemove: { ask.setAttachedPage(nil, for: thread?.id) }
                        )
                    }
                    ForEach(attachments) { file in
                        contextChip(
                            title: file.filename,
                            symbol: file.symbolName,
                            maxWidth: 160,
                            onRemove: {
                                ask.setAttachments(attachments.filter { $0.id != file.id }, for: thread?.id)
                            }
                        )
                    }
                }
            }
        }
    }

    /// A page Ask can see, by its icon, title and site.
    @ViewBuilder
    private func pageChip(_ tab: TabStateModel, title: String, onRemove: @escaping () -> Void) -> some View {
        if let model {
            let host = tab.address?.host() ?? ""
            let site = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
            contextChip(title: title, detail: site == title ? "" : site, maxWidth: 180, onRemove: onRemove) {
                OrbitTabFaviconView(tab: tab, favicons: model.browser.core.state.favicons, size: 14, cornerRadius: 3)
            }
            .help("Ask can see this page")
        }
    }

    /// Takes the page out of this chat, which then says nothing about it until it is attached again.
    private func removePage() {
        ask.setAttachedPage(nil, for: thread?.id)
        ask.setOmitsPage(true, for: thread?.id)
    }

    private func attachPage(of tab: TabStateModel) {
        ask.setAttachedPage(nil, for: thread?.id)
        ask.setOmitsPage(false, for: thread?.id)
        if pageTab?.id != tab.id { ask.setAttachedPage(model?.askPageContext(tab.id), for: thread?.id) }
    }

    private func contextChip(
        title: String, symbol: String, maxWidth: CGFloat, truncation: Text.TruncationMode = .middle,
        onRemove: (() -> Void)?
    ) -> some View {
        contextChip(title: title, maxWidth: maxWidth, truncation: truncation, onRemove: onRemove) {
            Image(systemName: symbol)
        }
    }

    private func contextChip(
        title: String, detail: String = "", maxWidth: CGFloat, truncation: Text.TruncationMode = .middle,
        onRemove: (() -> Void)?, @ViewBuilder icon: () -> some View
    ) -> some View {
        HStack(spacing: 4) {
            icon().accessibilityHidden(true)
            HStack(spacing: 4) {
                Text(verbatim: title)
                    .truncationMode(truncation)
                    .foregroundStyle(detail.isEmpty ? .secondary : .primary)
                if !detail.isEmpty { Text(verbatim: detail).layoutPriority(1) }
            }
            .lineLimit(1)
            .frame(maxWidth: maxWidth + (detail.isEmpty ? 0 : 60))
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            if let onRemove {
                Button(action: onRemove) {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove \(title)")
            }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 8)
        .frame(height: 22)
        .background(.fill.tertiary, in: Capsule())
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
                        .flatMap { Self.writeTempAttachmentPNG($0, named: "Dropped Image.png") }
                    Task { @MainActor in finish(file, true) }
                }
            }
        }
        return handled
    }

    /// Intercepts copied Finder files and clipboard images as attachments; returns `false` so
    /// plain text falls through to AppKit's native `NSTextView.paste(_:)`.
    private func pasteAttachmentIfAvailable() -> Bool {
        let board = NSPasteboard.general
        if let files = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
            as? [URL], !files.isEmpty
        {
            attach(files, to: thread?.id)
            return true
        }
        if board.string(forType: .string) == nil {
            let pngData = board.data(forType: .png)
            let tiffData = pngData == nil ? board.data(forType: .tiff) : nil
            if pngData != nil || tiffData != nil {
                pendingImportCount += 1
                let finish = makeAttachmentImportFinisher()
                Task.detached(priority: .userInitiated) {
                    let data =
                        pngData
                        ?? tiffData.flatMap { NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) }
                    let file = data.flatMap { Self.writeTempAttachmentPNG($0, named: "Pasted Image.png") }
                    await MainActor.run { finish(file, true) }
                }
                return true
            }
        }
        return false
    }

    // MARK: - Actions - Commands & Keyboard

    private func highlightedCommandRow(in rows: [OrbitOmniboxRow]) -> OrbitOmniboxRow? {
        guard let activeID = OrbitOmniboxRow.resolvedSelectedID(selectedCommandRowID, in: rows) else { return nil }
        return rows.first { $0.id == activeID }
    }

    private func moveCommandSelection(by delta: Int) -> Bool {
        guard showsCommandDropdown, !draftText.contains("\n") else { return false }
        let rows = commandRows
        guard !rows.isEmpty else { return false }
        selectedCommandRowID = OrbitOmniboxRow.moveSelection(selectedCommandRowID, by: delta, in: rows)
        return true
    }

    private func handleEscape() -> Bool {
        if showsCommandDropdown {
            commandDropdownDismissed = true
            selectedCommandRowID = nil
            return true
        }
        if selectedCommandRowID != nil {
            selectedCommandRowID = nil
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

    private func recallLastUserPrompt() -> String? {
        guard let lastPrompt = thread?.turns.last?.displayPrompt.trimmingCharacters(in: .whitespacesAndNewlines),
            !lastPrompt.isEmpty
        else { return nil }
        return lastPrompt
    }

    private func executeCommandRow(_ row: OrbitOmniboxRow) {
        if case .command(let command) = row.action {
            ask.setDraft("", for: thread?.id)
            command.action()
        }
        selectedCommandRowID = nil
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
            executeCommandRow(row)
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
        let active = ensureActiveThread()
        let prompt = typedPrompt.isEmpty ? String(localized: "What’s in the attached files?") : typedPrompt
        // The chat's own tab already goes with every prompt on this Mac. Any other page is named here, and in the
        // panel becomes the chat's own.
        let isOwnTab = !active.turns.isEmpty && pageTab?.id == active.boundTabID && active.hostDeviceID == nil
        let page =
            ask.attachedPage(for: active.id) ?? (isOwnTab ? nil : pageTab.flatMap { model?.askPageContext($0.id) })
        let boundTabID = isFullTab || active.isRunning || page?.selection != nil ? nil : page?.tabID
        let restoredQueued = steer && !ask.queuedFollowUps(in: active.id).isEmpty
        if ask.submit(
            prompt: prompt, steer: steer, in: active.id, page: page, attachments: files, boundTabID: boundTabID,
            spaceID: active.spaceID == nil ? page?.spaceID : nil)
        {
            if !restoredQueued {
                ask.setDraft("", for: active.id)
                ask.setAttachments([], for: pendingID)
            }
        }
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
                    Button("Providers Settings…", systemImage: "gearshape") { onOpenSettings(nil) }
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

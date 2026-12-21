import AppKit
import OhmAgentRuntime
import SwiftUI
import UniformTypeIdentifiers

/// Ask / New Tab composer card, hybrid omnibox suggestion dropdown, `@tab` / attachment context pills,
/// and workspace / model / effort controls.
struct OrbitAskComposerView: View {
    // MARK: - Variables

    let ask: AskSessionStore
    let model: BrowserRootModel?
    let thread: BrowserAskThread?
    let host: BrowserAskHost?
    let isUniversalNewTab: Bool
    let isFullTab: Bool
    var isVisible: Bool = true
    let readingWidth: CGFloat
    var dropdownMaxHeight: CGFloat = 280
    let focusRequest: Int
    @Binding var isComposerFocused: Bool
    let onOpenSettings: ((BrowserSettingsDestination?) -> Void)?
    let onCloseDrawer: (() -> Void)?
    let currentThreadID: () -> UUID?
    let ensureActiveThread: () -> BrowserAskThread

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pendingImportCount = 0
    @State private var showsStop = false
    @State private var isDropTargeted = false
    @State private var searchEngine = OrbitPaletteSearchEngine()
    @State private var selectedHybridRowID: String?
    @State private var hybridModeOverride: Bool?
    @State private var composerCardHeight: CGFloat = 0
    @State private var hybridDropdownDismissed = false

    private static let hybridDropdownRowHeight: CGFloat = 31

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
        !attachments.isEmpty
            || ask.attachedPage(for: thread?.id) != nil
            || ask.hasLockedAttachedPage(for: thread?.id)
            || thread?.workspacePath != nil
    }
    private var isCommandQuery: Bool {
        isUniversalNewTab && OrbitNewTabOmniboxRouter.isCommandQuery(trimmedPrompt)
    }
    private var showsHybridResults: Bool {
        isUniversalNewTab && !trimmedPrompt.isEmpty
    }
    private var showsHybridDropdown: Bool {
        showsHybridResults && !hybridDropdownDismissed && isComposerFocused
    }
    private var activeHybridIsAsk: Bool {
        OrbitNewTabOmniboxRouter.prefersAskByDefault(
            prompt: trimmedPrompt,
            hasAskContext: hasAskContext,
            override: hybridModeOverride
        )
    }
    private var showsHybridModePill: Bool {
        isUniversalNewTab && showsHybridResults && !isCommandQuery && !hasAskContext
    }
    private typealias ModelSelection = (
        providerID: String?, provider: BrowserAskProvider?, model: BrowserAskModel?, symbol: String, modelLabel: String
    )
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
        if isUniversalNewTab {
            return String(localized: "Search, enter URL, or ask…")
        }
        if !(thread?.turns.isEmpty ?? true) {
            return String(localized: "Follow up…")
        }
        if let host, !host.isLocal {
            return String(localized: "Ask \(host.name)…")
        }
        return String(localized: "Ask anything…")
    }
    private var isCenteredEmptyCard: Bool {
        isUniversalNewTab || (isFullTab && (thread?.turns.isEmpty ?? true))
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
        let activeMeta = rows.isEmpty ? nil : resolvedModelSelection

        VStack(spacing: 6) {
            if let blocker = ask.blocker(in: thread), blocker != .checking {
                HStack(spacing: 8) {
                    Text(verbatim: blocker.guidance ?? blocker.title)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    if let onOpenSettings {
                        Button("Settings") {
                            OrbitSettingsWindowController.shared.focusProvider(resolvedModelSelection.providerID)
                            onOpenSettings(.ask)
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.primary)
                    }
                }
                .frame(maxWidth: readingWidth)
            }

            if let thread {
                OrbitAskQueuedFollowUpsStrip(items: ask.visibleQueuedFollowUps(in: thread.id)) {
                    ask.removeQueuedFollowUp($0, in: thread.id)
                }
                .frame(maxWidth: readingWidth)
            }

            VStack(alignment: .leading, spacing: 10) {
                mergedContextChipRow
                OrbitAskComposerTextView(
                    text: draftBinding,
                    placeholder: composerPlaceholder,
                    fontSize: OrbitTokens.prose,
                    focusRequest: focusRequest,
                    isFocused: $isComposerFocused,
                    isVisible: isVisible,
                    onSubmit: { steer in
                        if thread?.isRunning == true, trimmedPrompt.isEmpty, attachments.isEmpty { return }
                        submitOrStop(activeRow: activeRow, steer: steer)
                    },
                    onEscape: handleEscape,
                    onMoveUp: { moveHybridSelection(by: -1) },
                    onMoveDown: { moveHybridSelection(by: 1) },
                    onTab: handleTabKey,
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
                    if showsHybridModePill {
                        hybridModePill
                            .transition(.opacity)
                    }
                    Spacer(minLength: 4)
                    modelControls
                    submitButton(activeRow: activeRow, sendEnabled: sendEnabled)
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 10)
            .frame(minWidth: 0, maxWidth: readingWidth)
            .background(
                colorScheme == .dark
                    ? AnyShapeStyle(.background.secondary) : AnyShapeStyle(Color(nsColor: .textBackgroundColor)),
                in: RoundedRectangle(cornerRadius: isCenteredEmptyCard ? 18 : 16, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: isCenteredEmptyCard ? 18 : 16, style: .continuous)
                    .strokeBorder(
                        isDropTargeted
                            ? Color.accentColor.opacity(0.75)
                            : isComposerFocused
                                ? OrbitTokens.windowSpecularRim(for: colorScheme)
                                : Color(nsColor: .separatorColor),
                        lineWidth: isDropTargeted ? 1.5 : 0.5
                    )
                    .allowsHitTesting(false)
            }
            .onDrop(of: [.fileURL, .image], isTargeted: $isDropTargeted, perform: handleDrop)
            .shadow(
                color: OrbitTokens.webCardShadow(for: colorScheme),
                radius: isCenteredEmptyCard ? 14 : 8,
                x: 0,
                y: isCenteredEmptyCard ? 4 : 2
            )
            .onGeometryChange(for: CGFloat.self) {
                $0.size.height
            } action: {
                composerCardHeight = $0
            }
            .overlay(alignment: .top) {
                if showsHybridDropdown, !rows.isEmpty, composerCardHeight > 0, let meta = activeMeta {
                    OrbitOmniboxSuggestionList(
                        rows: rows,
                        selectedID: $selectedHybridRowID,
                        rowHeight: Self.hybridDropdownRowHeight,
                        horizontalPadding: 8,
                        cornerRadius: 8,
                        maxHeight: dropdownMaxHeight,
                        showsReturnGlyph: true,
                        onSelect: { executeHybridRow($0) }
                    ) {
                        OrbitProviderIcon(providerID: meta.providerID, fallbackSymbol: meta.symbol, size: 14)
                    }
                    .frame(maxWidth: readingWidth)
                    .orbitFloatCard(cornerRadius: OrbitTokens.floatCornerRadius, colorScheme: colorScheme)
                    .offset(y: composerCardHeight + 6)
                    .transition(.opacity)
                }
            }
            .zIndex(1)

            if ask.hosts.count > 1 {
                HStack(spacing: 8) {
                    OrbitAskHostMenu(
                        ask: ask,
                        selectedHostID: thread?.hostDeviceID,
                        isDisabled: thread?.isRunning == true,
                        style: .pill
                    ) { hostID in
                        ask.setHost(hostID, for: ensureActiveThread().id)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.top, 2)
                .frame(maxWidth: readingWidth)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 12)
        .frame(minWidth: 0, maxWidth: .infinity)
        .onChange(of: model?.chrome.startPageFocusRequest) { _, _ in
            guard isFullTab else { return }
            hybridDropdownDismissed = false
            resetHybridSelection(clearOverride: true)
        }
        .onChange(of: draftText) { _, newValue in
            hybridDropdownDismissed = false
            resetHybridSelection(clearOverride: newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            scheduleHybridSearch(for: newValue)
        }
        .onChange(of: isComposerFocused) { _, focused in
            if focused {
                hybridDropdownDismissed = false
                scheduleComposerPrewarm()
            }
        }
        .onChange(of: hybridModeOverride) { _, _ in refreshHybridSearch() }
        .onChange(of: hasAskContext) { _, _ in refreshHybridSearch() }
        .onChange(of: model?.browser.shownSpace?.id) { _, _ in
            resetHybridSelection(clearOverride: false)
            refreshHybridSearch()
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
            resetHybridSelection(clearOverride: true)
            refreshHybridSearch()
            if isVisible, thread?.hostDeviceID == nil {
                scheduleComposerPrewarm()
            }
        }
        .onChange(of: isUniversalNewTab, initial: true) { _, universal in
            if universal {
                scheduleHybridSearch(for: draftText)
            } else {
                searchEngine.clear()
                resetHybridSelection(clearOverride: true)
            }
        }
        .onDisappear {
            searchEngine.cancel()
            ask.cancelScheduledPrewarm()
        }
        .task(id: thread?.runningTurn?.id) {
            showsStop = false
            guard thread?.isRunning == true else { return }
            try? await Task.sleep(for: .milliseconds(350))
            showsStop = !Task.isCancelled
        }
    }

    // MARK: - Actions - Workspace & Context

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

    /// Single `+` menu consolidating files, workspace folder, and `@tab` context.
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
            Image(systemName: "plus")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 24)
                .contentShape(Circle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .accessibilityLabel("Add Context")
        .help("Attach files, folder, or browser tab")
    }

    /// Single horizontal chip row inside the composer card combining workspace, tab, and file attachments.
    @ViewBuilder
    private var mergedContextChipRow: some View {
        let attachedPage = ask.attachedPage(for: thread?.id)
        let workspaceName = thread?.workspaceName
        if attachedPage != nil || workspaceName != nil || !attachments.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    if let workspaceName {
                        contextChip(
                            title: workspaceName,
                            weight: .medium,
                            maxWidth: 150,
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
                            leading: {
                                Text("@tab")
                                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(Color.accentColor)
                            },
                            onRemove: { ask.setAttachedPage(nil, for: thread?.id) }
                        )
                    }
                    ForEach(attachments) { file in
                        contextChip(
                            title: file.filename,
                            maxWidth: 160,
                            leading: { Image(systemName: file.symbolName).font(.system(size: 10.5)) },
                            onRemove: {
                                ask.setAttachments(attachments.filter { $0.id != file.id }, for: thread?.id)
                            }
                        )
                    }
                }
            }
        }
    }

    private func contextChip<Leading: View>(
        title: String,
        weight: Font.Weight = .regular,
        maxWidth: CGFloat,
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

    // MARK: - Actions - Hybrid Omnibox

    private var hybridOmniboxRows: [OrbitOmniboxRow] {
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
            .map { OrbitOmniboxRow(command: $0, showsCommandSubtitle: true) }
        }
        let meta = resolvedModelSelection
        let askRow = OrbitOmniboxRow(
            id: "hybrid-ask",
            title: query,
            subtitle: "Ask · \(meta.modelLabel)",
            symbol: meta.symbol,
            isAsk: true,
            action: .ask
        )

        var navRows: [OrbitOmniboxRow] = []
        if let model, searchEngine.lastQueryText == query {
            navRows = searchEngine.mappedNavigationItems(
                favicons: model.browser.core.state.favicons,
                includeFolders: false,
                limit: 5
            )
            .map { OrbitOmniboxRow(navigation: $0, usesActionLabels: true) }
        }

        if navRows.isEmpty {
            let isAddress = OrbitNewTabOmniboxRouter.looksLikeAddress(query)
            navRows.append(
                OrbitOmniboxRow(
                    id: "hybrid-fallback-\(query)",
                    title: query,
                    subtitle: isAddress ? String(localized: "Open") : String(localized: "Search"),
                    symbol: isAddress ? "globe" : "magnifyingglass",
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

    private var hybridModePill: some View {
        OrbitOmniboxModePicker(
            mode: Binding(
                get: { activeHybridIsAsk ? .ask : .search },
                set: { next in setHybridModeOverride(next == .ask) }
            )
        )
    }

    private func setHybridModeOverride(_ isAsk: Bool) {
        withAnimation(reduceMotion ? nil : OrbitTokens.microSpring) {
            hybridModeOverride = isAsk
            selectedHybridRowID = nil
        }
    }

    private func highlightedHybridRow(in rows: [OrbitOmniboxRow]) -> OrbitOmniboxRow? {
        guard let activeID = OrbitOmniboxRow.resolvedSelectedID(selectedHybridRowID, in: rows) else { return nil }
        return rows.first { $0.id == activeID }
    }

    private func moveHybridSelection(by delta: Int) -> Bool {
        guard showsHybridDropdown, !draftText.contains("\n") else { return false }
        let rows = hybridOmniboxRows
        guard !rows.isEmpty else { return false }
        selectedHybridRowID = OrbitOmniboxRow.moveSelection(selectedHybridRowID, by: delta, in: rows)
        return true
    }

    private func handleTabKey() -> Bool {
        guard showsHybridResults, !hasAskContext, !isCommandQuery else { return false }
        let currentIsAsk = highlightedHybridRow(in: hybridOmniboxRows)?.isAsk == true
        setHybridModeOverride(!currentIsAsk)
        return true
    }

    private func handleEscape() -> Bool {
        if showsHybridDropdown {
            hybridDropdownDismissed = true
            resetHybridSelection(clearOverride: true)
            return true
        }
        if selectedHybridRowID != nil || hybridModeOverride != nil {
            resetHybridSelection(clearOverride: true)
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

    private func resetHybridSelection(clearOverride: Bool) {
        selectedHybridRowID = nil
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
        searchEngine.queryLocation(
            text: trimmed,
            model: model,
            spaceID: space.id,
            pageID: nil,
            allowsCompletion: false,
            allowsRemoteSuggestions: allowsRemote
        )
    }

    private func executeHybridRow(_ row: OrbitOmniboxRow) {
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

        if let remoteHostID = targetHostID, providers.isEmpty {
            if ask.refreshingRemoteHosts.contains(remoteHostID) {
                HStack(spacing: 5) {
                    ProgressView().controlSize(.mini).scaleEffect(0.65)
                    Text("Loading models…")
                }
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            } else {
                Button {
                    Task { await ask.refreshRemoteProviders(for: remoteHostID, forceRefresh: true) }
                } label: {
                    Label("Refresh models", systemImage: "arrow.clockwise")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        } else {
            HStack(spacing: 5) {
                Menu {
                    Group {
                        ForEach(providers) { p in
                            Section(p.title) {
                                if !p.isReady {
                                    if let onOpenSettings, targetHostID == nil {
                                        Button {
                                            OrbitSettingsWindowController.shared.focusProvider(p.id)
                                            onOpenSettings(.ask)
                                        } label: {
                                            Label(
                                                "\(p.readiness.title) — Sign In…", systemImage: "exclamationmark.circle"
                                            )
                                        }
                                    } else {
                                        Label(p.readiness.title, systemImage: "exclamationmark.circle")
                                    }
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
                            Task {
                                if let remoteHostID = targetHostID {
                                    await ask.refreshRemoteProviders(for: remoteHostID, forceRefresh: true)
                                } else {
                                    await ask.refreshProviders()
                                }
                            }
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
                        OrbitProviderIcon(providerID: providerID, fallbackSymbol: selection.symbol, size: 14)
                        Text(verbatim: label).foregroundStyle(.primary.opacity(0.86))
                    }
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.visible)
                .fixedSize()
                .help("Change model")
                .accessibilityLabel("Model: \(label)")

                if let provider, provider.isReady, let model, model.efforts.count > 1,
                    let effort = model.efforts.first(where: { $0.id == effortID }) ?? model.efforts.first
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
                                    systemImage: level.id == effort.id
                                        ? "checkmark" : "gauge.with.dots.needle.50percent")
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
    }

    private func modelChoices(_ models: [BrowserAskModel], provider: BrowserAskProvider, selected: String?) -> some View
    {
        let defaults = ask.defaultSelection(for: targetHostID)
        return ForEach(models) { model in
            let isChosen = provider.id == (thread?.providerID ?? defaults.providerID) && model.id == selected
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

    private func submitButton(activeRow: OrbitOmniboxRow?, sendEnabled: Bool) -> some View {
        let isRunning = thread?.isRunning == true
        let isStop = isRunning && trimmedPrompt.isEmpty && attachments.isEmpty && showsStop
        return Button {
            submitOrStop(activeRow: activeRow, steer: false)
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
        .help(
            isStop
                ? LocalizedStringKey("Stop (Esc)")
                : (isRunning && !isUniversalNewTab
                    ? LocalizedStringKey("Return to queue · ⌘Return to steer")
                    : LocalizedStringKey("Send (Return)"))
        )
    }

    private func canSend(activeRow: OrbitOmniboxRow?) -> Bool {
        if isCommandQuery { return activeRow != nil }
        if let row = activeRow, !row.isAsk { return true }
        return (!trimmedPrompt.isEmpty || !attachments.isEmpty) && ask.sendBlocker(in: thread) == nil
    }

    private func submitOrStop(activeRow: OrbitOmniboxRow?, steer: Bool) {
        if thread?.isRunning == true, trimmedPrompt.isEmpty, attachments.isEmpty {
            if let thread, let turn = thread.runningTurn { ask.stop(thread.id, turn: turn.id) }
            return
        }
        if let row = activeRow {
            executeHybridRow(row)
            return
        }
        if isCommandQuery { return }
        submitAsk(steer: steer)
    }

    private func scheduleComposerPrewarm() {
        guard isVisible,
            let model,
            !model.browser.isPrivateBrowsing,
            !model.selectedSpaceIsLocked,
            thread?.hostDeviceID == nil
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
        guard
            (!trimmedPrompt.isEmpty || !attachments.isEmpty) && pendingImportCount == 0
                && ask.sendBlocker(in: thread) == nil
                && !ask.hasLockedAttachedPage(for: thread?.id)
        else { return }
        let pendingID = thread?.id
        let typedPrompt = trimmedPrompt
        let files = attachments
        let active = ensureActiveThread()
        let prompt = typedPrompt.isEmpty ? String(localized: "What’s in the attached files?") : typedPrompt
        let page = ask.attachedPage(for: active.id)
        let restoredQueued = steer && !ask.queuedFollowUps(in: active.id).isEmpty
        if ask.submit(prompt: prompt, steer: steer, in: active.id, page: page, attachments: files) {
            if !restoredQueued {
                ask.setDraft("", for: active.id)
                ask.setAttachments([], for: pendingID)
            }
        }
    }
}

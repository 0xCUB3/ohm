import AppKit
import OhmAgentRuntime
import SwiftUI
import UniformTypeIdentifiers

/// Ask-only composer card, `>` browser command dropdown, current page / attachment context pills,
/// and workspace / model / effort controls.
struct OrbitAskComposerView: View {
    // MARK: - Static Variables

    private static let commandDropdownRowHeight: CGFloat = 31
    private static let composerFontSize: CGFloat = 14
    private static let minimumComposerTextHeight: CGFloat = 38
    private static let composerCornerRadius: CGFloat = 16
    private static let submitButtonSize: CGFloat = 32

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

    @Environment(\.colorScheme) private var colorScheme
    @State private var pendingImportCount = 0
    @State private var showsStop = false
    @State private var showsModelPicker = false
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
            .background(Color(nsColor: .textBackgroundColor), in: cardShape)
            .shadow(
                color: Color.black.opacity(colorScheme == .dark ? 0.22 : 0.06),
                radius: 10,
                x: 0,
                y: 2
            )
            .overlay {
                cardShape
                    .strokeBorder(
                        isDropTargeted ? Color.accentColor : Color(nsColor: .separatorColor),
                        lineWidth: isDropTargeted ? 1.5 : 0.5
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
                    let dropdownShape = RoundedRectangle(cornerRadius: 10, style: .continuous)
                    OrbitOmniboxSuggestionList(
                        rows: rows,
                        selectedID: $selectedCommandRowID,
                        rowHeight: Self.commandDropdownRowHeight,
                        horizontalPadding: 8,
                        cornerRadius: 7,
                        maxHeight: dropdownMaxHeight,
                        showsReturnGlyph: true,
                        onSelect: { executeCommandRow($0) }
                    ) {
                        OrbitProviderIcon(providerID: meta.providerID, fallbackSymbol: meta.symbol, size: 14)
                    }
                    .frame(maxWidth: readingWidth)
                    .background(Color(nsColor: .controlBackgroundColor), in: dropdownShape)
                    .overlay {
                        dropdownShape
                            .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5)
                            .allowsHitTesting(false)
                    }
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
                showsModelPicker = false
                ask.cancelScheduledPrewarm(clearDraftReservation: true)
            }
        }
        .onChange(of: model?.browser.isPrivateBrowsing) { _, isPrivate in
            if isPrivate == true {
                showsModelPicker = false
                ask.cancelScheduledPrewarm(clearDraftReservation: true)
            }
        }
        .onChange(of: thread?.id) { _, _ in
            selectedCommandRowID = nil
            showsModelPicker = false
            if isVisible, thread?.hostDeviceID == nil {
                scheduleComposerPrewarm()
            }
        }
        .onChange(of: targetHostID) { _, _ in
            showsModelPicker = false
        }
        .onChange(of: thread?.isRunning) { _, running in
            if running == true {
                showsModelPicker = false
            }
        }
        .onDisappear {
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
                    if let activePage = currentWebPageContext {
                        Divider()
                        Button {
                            ask.setAttachedPage(attached == nil ? activePage : nil, for: thread?.id)
                        } label: {
                            Label(
                                attached == nil ? "Attach Current Page" : "Detach Current Page",
                                systemImage: attached == nil ? "doc.text" : "xmark.circle")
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
            Image(systemName: "plus")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 24)
                .contentShape(Circle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .accessibilityLabel("Add Context")
        .help("Attach files, folder, or current page")
    }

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
                            title: attachedPage.selection.map {
                                $0.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                            } ?? attachedPage.displayTitle,
                            weight: .regular,
                            maxWidth: 180,
                            truncation: attachedPage.selection == nil ? .middle : .tail,
                            leading: {
                                Image(systemName: attachedPage.selection == nil ? "doc.text" : "text.quote")
                                    .font(.system(size: 10.5, weight: .medium))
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
        truncation: Text.TruncationMode = .middle,
        @ViewBuilder leading: () -> Leading,
        onRemove: (() -> Void)?
    ) -> some View {
        HStack(spacing: 4) {
            leading()
            Text(verbatim: title)
                .font(.system(size: 11.5, weight: weight))
                .lineLimit(1)
                .truncationMode(truncation)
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
        let isModelLocked = thread?.isRunning == true
        let accessibilitySummary =
            if let activeEffort {
                String(localized: "Model: \(label), effort: \(activeEffort.title)")
            } else {
                String(localized: "Model: \(label)")
            }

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
            Button {
                showsModelPicker.toggle()
            } label: {
                HStack(spacing: 5) {
                    OrbitProviderIcon(providerID: providerID, fallbackSymbol: selection.symbol, size: 14)
                    Text(verbatim: label)
                        .foregroundStyle(.primary.opacity(0.86))
                    if let activeEffort {
                        Text(verbatim: "·")
                            .foregroundStyle(.tertiary)
                        Text(verbatim: activeEffort.title)
                            .foregroundStyle(.secondary)
                    }
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            .buttonStyle(.plain)
            .fixedSize()
            .disabled(isModelLocked)
            .help(
                isModelLocked
                    ? LocalizedStringKey("Model locked while running")
                    : LocalizedStringKey("Change model or effort")
            )
            .accessibilityLabel(accessibilitySummary)
            .accessibilityIdentifier("orbit-ask-model-picker")
            .ohmPopover(
                isPresented: $showsModelPicker,
                arrowEdge: presentsCommandListBelow ? .bottom : .top
            ) {
                OrbitAskModelPickerPopover(
                    ask: ask,
                    providers: providers,
                    targetHostID: targetHostID,
                    activeProviderID: thread?.providerID ?? defaults.providerID,
                    selectedProvider: provider,
                    selectedModel: model,
                    selectedEffortID: effortID,
                    isRunning: isModelLocked,
                    onSelectModel: { chosenProvider, chosenModel in
                        guard thread?.isRunning != true, self.model?.selectedSpaceIsLocked != true,
                            self.model?.browser.isPrivateBrowsing != true
                        else { return }
                        let active = ensureActiveThread()
                        let effort = active.effortID.flatMap { id in chosenModel.efforts.first { $0.id == id } }
                        ask.setModel(
                            providerID: chosenProvider.id,
                            modelID: chosenModel.id,
                            effortID: effort?.id ?? chosenModel.defaultEffortID,
                            for: active.id
                        )
                        showsModelPicker = false
                    },
                    onSelectEffort: { chosenProvider, chosenModel, level in
                        guard thread?.isRunning != true, self.model?.selectedSpaceIsLocked != true,
                            self.model?.browser.isPrivateBrowsing != true
                        else { return }
                        ask.setModel(
                            providerID: chosenProvider.id,
                            modelID: chosenModel.id,
                            effortID: level.id,
                            for: ensureActiveThread().id
                        )
                    },
                    onOpenSettings: onOpenSettings,
                    onDismiss: { showsModelPicker = false }
                )

            }
        }
    }

    @ViewBuilder
    private func submitButton(activeRow: OrbitOmniboxRow?, sendEnabled: Bool) -> some View {
        let isRunning = thread?.isRunning == true
        let hasContent = !trimmedPrompt.isEmpty || !attachments.isEmpty
        let isStop = isRunning && !hasContent && showsStop
        let showQueueAndSteer = isRunning && !isCommandQuery && !isStop && hasContent

        HStack(spacing: 6) {
            if showQueueAndSteer {
                Button {
                    submitOrStop(activeRow: nil, steer: true)
                } label: {
                    Image(systemName: "arrow.turn.up.right")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(sendEnabled ? Color.primary : .secondary)
                        .frame(width: Self.submitButtonSize, height: Self.submitButtonSize)
                        .background(
                            Color.primary.opacity(sendEnabled ? 0.09 : 0.05),
                            in: Circle()
                        )
                }
                .buttonStyle(.plain)
                .disabled(!sendEnabled)
                .accessibilityLabel("Steer now")
                .help(LocalizedStringKey("Steer current turn (⌘Return)"))
            }

            Button {
                submitOrStop(activeRow: activeRow, steer: false)
            } label: {
                let symbol =
                    if isStop {
                        "stop.fill"
                    } else if showQueueAndSteer {
                        "text.append"
                    } else {
                        activeRow?.submitSymbol ?? "arrow.up"
                    }
                let backgroundColor: Color =
                    if isStop {
                        .red
                    } else if sendEnabled {
                        .accentColor
                    } else {
                        Color.primary.opacity(0.07)
                    }
                let foregroundColor: Color =
                    isStop || sendEnabled ? .white : .secondary

                Image(systemName: symbol)
                    .font(.system(size: isStop ? 11 : 13.5, weight: .semibold))
                    .foregroundStyle(foregroundColor)
                    .frame(width: Self.submitButtonSize, height: Self.submitButtonSize)
                    .background(backgroundColor, in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(!(sendEnabled || isStop))
            .accessibilityLabel(
                isStop
                    ? "Stop"
                    : (showQueueAndSteer
                        ? "Queue follow-up"
                        : (activeRow?.submitAccessibilityLabel ?? "Send"))
            )
            .help(
                isStop
                    ? LocalizedStringKey("Stop (Esc)")
                    : (showQueueAndSteer
                        ? LocalizedStringKey("Queue follow-up (Return) · Steer now (⌘Return)")
                        : LocalizedStringKey("Send (Return)"))
            )
        }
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

// MARK: - Model & Effort Picker Popover

private struct OrbitAskModelPickerPopover: View {
    // MARK: - Types

    private struct ModelEntry: Identifiable {
        let provider: BrowserAskProvider
        let model: BrowserAskModel
        let groupPrefix: String?
        let isSelected: Bool
        var id: String { "\(provider.id)::\(model.id)" }
    }

    private struct ProviderSection: Identifiable {
        let provider: BrowserAskProvider
        let entries: [ModelEntry]
        var id: String { provider.id }
    }

    // MARK: - Variables

    let ask: AskSessionStore
    let providers: [BrowserAskProvider]
    let targetHostID: UUID?
    let activeProviderID: String?
    let selectedProvider: BrowserAskProvider?
    let selectedModel: BrowserAskModel?
    let selectedEffortID: String?
    let isRunning: Bool
    let onSelectModel: (BrowserAskProvider, BrowserAskModel) -> Void
    let onSelectEffort: (BrowserAskProvider, BrowserAskModel, BrowserAskEffort) -> Void
    let onOpenSettings: ((BrowserSettingsDestination?) -> Void)?
    let onDismiss: () -> Void

    @FocusState private var isSearchFocused: Bool
    @State private var searchText = ""
    @State private var highlightedEntryID: String?
    @State private var hoveredEntryID: String?

    private var trimmedQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private var sections: [ProviderSection] {
        let query = trimmedQuery
        return providers.compactMap { provider in
            if !provider.isReady {
                let matches =
                    query.isEmpty
                    || provider.title.lowercased().contains(query)
                    || provider.readiness.title.lowercased().contains(query)
                return matches ? ProviderSection(provider: provider, entries: []) : nil
            }
            let orderedModels: [(model: BrowserAskModel, groupPrefix: String?)]
            if provider.id == "pi", provider.models.count > 8 {
                let defaults = provider.models.filter(\.isDefault).map { ($0, nil as String?) }
                let grouped = provider.models.filter { !$0.isDefault }
                    .map { candidate -> (model: BrowserAskModel, groupPrefix: String?) in
                        let prefix = String(candidate.id.prefix { $0 != "/" })
                        return (candidate, prefix.isEmpty ? nil : prefix)
                    }
                    .sorted { lhs, rhs in
                        let leftGroup = lhs.groupPrefix ?? ""
                        let rightGroup = rhs.groupPrefix ?? ""
                        if leftGroup != rightGroup { return leftGroup < rightGroup }
                        return lhs.model.title.localizedCaseInsensitiveCompare(rhs.model.title) == .orderedAscending
                    }
                orderedModels = defaults + grouped
            } else {
                orderedModels = provider.models.map { ($0, nil) }
            }
            let entries = orderedModels.compactMap { item -> ModelEntry? in
                if !query.isEmpty {
                    let matches =
                        item.model.title.lowercased().contains(query)
                        || item.model.id.lowercased().contains(query)
                        || provider.title.lowercased().contains(query)
                        || (item.groupPrefix?.lowercased().contains(query) == true)
                    guard matches else { return nil }
                }
                let isSelected = provider.id == activeProviderID && item.model.id == selectedModel?.id
                return ModelEntry(
                    provider: provider,
                    model: item.model,
                    groupPrefix: item.groupPrefix,
                    isSelected: isSelected
                )
            }
            guard !entries.isEmpty else { return nil }
            return ProviderSection(provider: provider, entries: entries)
        }
    }

    private var allSelectableEntries: [ModelEntry] {
        sections.flatMap(\.entries)
    }

    private var activeEffort: BrowserAskEffort? {
        guard let selectedProvider, selectedProvider.isReady,
            let selectedModel, selectedModel.efforts.count > 1
        else { return nil }
        return selectedModel.efforts.first(where: { $0.id == selectedEffortID }) ?? selectedModel.efforts.first
    }

    private var isRefreshingRemote: Bool {
        guard let targetHostID else { return false }
        return ask.refreshingRemoteHosts.contains(targetHostID)
    }

    // MARK: - Body

    var body: some View {
        let currentSections = sections
        let flatEntries = currentSections.flatMap(\.entries)
        let activeHighlightID = resolvedHighlightedID(in: flatEntries)

        VStack(alignment: .leading, spacing: 0) {
            searchBar(entries: flatEntries, highlightedID: activeHighlightID)
            Divider()

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        if currentSections.isEmpty {
                            Text("No matching models")
                                .font(.system(size: 12))
                                .foregroundStyle(.tertiary)
                                .frame(maxWidth: .infinity, alignment: .center)
                                .padding(.vertical, 20)
                        } else {
                            ForEach(currentSections) { section in
                                providerSection(section, highlightedID: activeHighlightID)
                            }
                        }
                    }
                    .padding(8)
                }
                .onChange(of: activeHighlightID) { _, id in
                    if let id {
                        proxy.scrollTo(id, anchor: .center)
                    }
                }
            }
            .frame(maxHeight: 280)

            if let selectedProvider, selectedProvider.isReady,
                let selectedModel, selectedModel.efforts.count > 1,
                let activeEffort
            {
                Divider()
                effortBar(provider: selectedProvider, model: selectedModel, current: activeEffort)
            }

            Divider()
            footer
        }
        .frame(width: 300)
        .onAppear {
            isSearchFocused = true
            highlightedEntryID = flatEntries.first(where: \.isSelected)?.id ?? flatEntries.first?.id
        }
        .onChange(of: searchText) { _, _ in
            let nextEntries = allSelectableEntries
            if trimmedQuery.isEmpty {
                highlightedEntryID = nextEntries.first(where: \.isSelected)?.id ?? nextEntries.first?.id
            } else {
                highlightedEntryID = nextEntries.first?.id
            }
        }
        .onKeyPress(.downArrow) {
            moveHighlight(by: 1, in: allSelectableEntries)
            return .handled
        }
        .onKeyPress(.upArrow) {
            moveHighlight(by: -1, in: allSelectableEntries)
            return .handled
        }
        .onExitCommand {
            handleEscape()
        }
    }

    // MARK: - Actions - Subviews

    private func searchBar(entries: [ModelEntry], highlightedID: String?) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.tertiary)
            TextField("Search models…", text: $searchText)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .focused($isSearchFocused)
                .accessibilityLabel("Search models")
                .onSubmit {
                    guard !isRunning,
                        let id = highlightedID,
                        let entry = entries.first(where: { $0.id == id })
                    else { return }
                    onSelectModel(entry.provider, entry.model)
                }
                .onExitCommand {
                    handleEscape()
                }
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                    isSearchFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private func providerSection(_ section: ProviderSection, highlightedID: String?) -> some View {
        let provider = section.provider
        return VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: provider.title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.top, 2)
                .padding(.bottom, 1)

            if !provider.isReady {
                if let onOpenSettings, targetHostID == nil {
                    Button {
                        OrbitSettingsWindowController.shared.focusProvider(provider.id)
                        onDismiss()
                        onOpenSettings(.ask)
                    } label: {
                        Label("\(provider.readiness.title) — Sign In…", systemImage: "exclamationmark.circle")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .buttonStyle(.plain)
                } else {
                    Label(provider.readiness.title, systemImage: "exclamationmark.circle")
                        .font(.system(size: 12))
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                }
            } else {
                ForEach(section.entries) { entry in
                    modelRow(entry, isHighlighted: entry.id == highlightedID)
                        .id(entry.id)
                }
            }
        }
    }

    private func modelRow(_ entry: ModelEntry, isHighlighted: Bool) -> some View {
        let isHovered = hoveredEntryID == entry.id
        return Button {
            guard !isRunning else { return }
            onSelectModel(entry.provider, entry.model)
        } label: {
            HStack(spacing: 7) {
                OrbitProviderIcon(providerID: entry.provider.id, fallbackSymbol: entry.provider.symbol, size: 14)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: entry.model.title)
                        .font(.system(size: 12.5, weight: entry.isSelected ? .medium : .regular))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if let groupPrefix = entry.groupPrefix {
                        Text(verbatim: groupPrefix)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 6)
                if entry.isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                (isHighlighted || isHovered) ? Color.primary.opacity(0.07) : Color.clear,
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isRunning)
        .accessibilityLabel(
            entry.groupPrefix.map { "\(entry.provider.title), \($0), \(entry.model.title)" }
                ?? "\(entry.provider.title), \(entry.model.title)"
        )
        .accessibilityAddTraits(entry.isSelected ? .isSelected : [])
        .onHover { hovering in
            if hovering {
                hoveredEntryID = entry.id
                highlightedEntryID = entry.id
            } else if hoveredEntryID == entry.id {
                hoveredEntryID = nil
            }
        }
    }

    private func effortBar(
        provider: BrowserAskProvider,
        model: BrowserAskModel,
        current: BrowserAskEffort
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Effort")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(model.efforts) { level in
                        let isChosen = level.id == current.id
                        Button {
                            guard !isRunning else { return }
                            onSelectEffort(provider, model, level)
                        } label: {
                            Text(verbatim: level.title)
                                .font(.system(size: 11.5, weight: isChosen ? .semibold : .regular))
                                .foregroundStyle(isChosen ? Color.accentColor : .secondary)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(
                                    isChosen ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.05),
                                    in: Capsule()
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(isRunning)
                        .accessibilityLabel("\(level.title) effort")
                        .accessibilityAddTraits(isChosen ? .isSelected : [])
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private var footer: some View {
        HStack(spacing: 8) {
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
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .disabled(isRefreshingRemote)

            Spacer(minLength: 4)

            if let onOpenSettings {
                Button {
                    onDismiss()
                    onOpenSettings(.ask)
                } label: {
                    Label("Providers Settings…", systemImage: "gearshape")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
    }

    // MARK: - Actions - Keyboard

    private func resolvedHighlightedID(in entries: [ModelEntry]) -> String? {
        guard !entries.isEmpty else { return nil }
        if let highlightedEntryID, entries.contains(where: { $0.id == highlightedEntryID }) {
            return highlightedEntryID
        }
        return entries.first(where: \.isSelected)?.id ?? entries.first?.id
    }

    private func moveHighlight(by delta: Int, in entries: [ModelEntry]) {
        guard !entries.isEmpty else {
            highlightedEntryID = nil
            return
        }
        if let currentID = resolvedHighlightedID(in: entries),
            let index = entries.firstIndex(where: { $0.id == currentID })
        {
            let nextIndex = max(0, min(entries.count - 1, index + delta))
            highlightedEntryID = entries[nextIndex].id
        } else {
            highlightedEntryID = entries.first?.id
        }
    }

    private func handleEscape() {
        if !searchText.isEmpty {
            searchText = ""
            isSearchFocused = true
        } else {
            onDismiss()
        }
    }
}

import AppKit
import OhmAgentRuntime
import OhmCore
import SwiftUI
import UniformTypeIdentifiers

/// Ask-only composer card, `>` for browser commands, `/` for the agent's, `@` for tabs and files, chips for the page
/// and everything attached, and workspace / model / effort controls.
struct OrbitAskComposerView: View {
    // MARK: - Static Variables

    private static let composerFontSize: CGFloat = 14
    private static let minimumComposerTextHeight: CGFloat = 38
    /// Pasted text longer than this, in characters or lines, becomes a file.
    private static let longPaste = (characters: 4000, lines: 80)
    private static let composerCornerRadius: CGFloat = 16

    // MARK: - Types

    private typealias ModelSelection = (
        providerID: String?, provider: BrowserAskProvider?, model: BrowserAskModel?, symbol: String, modelLabel: String
    )

    private struct FolderProbe: Equatable, Sendable {
        let path: String?
        let exists: Bool
        let isGitRepo: Bool
    }

    /// One thing the next prompt goes with.
    fileprivate struct ContextChip: Identifiable {
        enum Icon {
            case symbol(String)
            case tab(TabStateModel)
            case folder(ChatFolder)
        }

        let id: String
        let title: String
        var site = ""
        let icon: Icon
        var truncation = Text.TruncationMode.middle
        /// The words in the chat it quotes, which the person may comment on.
        var quote: ChatQuote?
        /// Goes to what it names.
        var open: (() -> Void)?
        let remove: (() -> Void)?

        var isPage: Bool { if case .tab = icon { true } else { false } }
    }

    // MARK: - Variables

    let ask: AskSessionStore
    let quoting: OrbitAskQuoting
    let model: BrowserRootModel?
    let thread: BrowserAskThread?
    let host: BrowserAskHost?
    let isFullTab: Bool
    var isVisible: Bool = true
    let readingWidth: CGFloat
    var presentsCommandListBelow: Bool = false
    let focusRequest: Int
    @Binding var isComposerFocused: Bool
    /// Whether the folders to choose from are open, on the folder's chip or, without one, the Add Context button.
    let onEditFolder: (AskFolder) -> Void
    let onOpenSettings: ((BrowserSettingsDestination?) -> Void)?
    let onCloseDrawer: (() -> Void)?
    /// The chat shown, or the Space while it has a new one, which is what is written goes by.
    let chatID: UUID?
    /// The same by now, for what took a while.
    let composerID: () -> UUID?
    let ensureActiveThread: () -> BrowserAskThread

    @State private var pendingImportCount = 0
    @State private var showsStop = false
    @State private var isDropTargeted = false
    @State private var selectedRowID: String?
    @State private var suggestionsDismissed = false
    /// The files the `@` being typed could mean.
    @State private var files: [String] = []
    @State private var showsModels = false
    @State private var browsedMac: BrowserAskHost?
    @State private var caret = 0
    /// The earlier prompt the field shows, counted from the newest.
    @State private var recalledPrompt: Int?
    /// The chip the arrows reached, which Backspace removes.
    @State private var selectedChipID: String?
    @State private var composerCardHeight: CGFloat = 0
    @State private var isMovingToWorktree = false
    @State private var cachedFolderProbe = FolderProbe(path: nil, exists: true, isGitRepo: false)
    @AppStorage(AskFollowUpBehavior.storageKey) private var followUpBehavior = AskFollowUpBehavior.standard

    private var attachments: [BrowserAskAttachment] { ask.attachments(for: chatID) }
    private var quotes: [ChatQuote] { ask.quotes(for: chatID) }
    private var draftText: String { ask.draft(for: chatID) }
    private var hasNothingToSend: Bool { trimmedPrompt.isEmpty && attachments.isEmpty && quotes.isEmpty }
    private var trimmedPrompt: String { draftText.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var draftBinding: Binding<String> {
        Binding(get: { ask.draft(for: chatID) }, set: { ask.setDraft($0, for: chatID) })
    }
    /// The insertion point, which the text may have been cut short of since, as when it is sent.
    private var caretOffset: Int { min(caret, draftText.utf16.count) }
    private var isCommandQuery: Bool { trimmedPrompt.hasPrefix(">") }
    private var showsSuggestions: Bool {
        (isCommandQuery || mention != nil) && !suggestionsDismissed && isComposerFocused
    }
    private var mention: BrowserAskMention? { BrowserAskMention(in: draftText, caret: caretOffset) }
    private var targetHostID: UUID? { host?.id }
    private var hostProviders: [BrowserAskProvider] { ask.providers(for: targetHostID) }
    private var resolvedModelSelection: ModelSelection {
        let (pid, mid, _) = thread.map(ask.selection) ?? ask.defaultSelection(for: askFolder)
        let provider =
            ask.provider(pid, for: targetHostID) ?? hostProviders.first(where: \.isReady) ?? hostProviders.first
        let model = provider?.models.first { $0.id == mid } ?? provider?.defaultModel
        return (
            provider?.id ?? pid, provider, model, provider?.symbol ?? "cpu", model?.title ?? provider?.title ?? "Ask"
        )
    }
    /// Whether the window is private or its Space locked, where nothing is asked or handed over.
    private var isShutOut: Bool { model?.browser.isPrivateBrowsing == true || model?.selectedSpaceIsLocked == true }
    /// What the chat's agent offers, while its Space lets anything be asked there.
    private var offer: AskOffer {
        model == nil || isShutOut || ask.sendBlocker(in: thread) != nil ? .init() : ask.offer(for: thread?.id)
    }
    /// What the agent suggests the person says next, while they have nothing to say of their own.
    private var suggestion: String? {
        draftText.isEmpty && thread?.isRunning == false ? offer.suggestion : nil
    }
    private var ghost: OrbitAskComposerTextView.Ghost {
        let text = draftText
        if let suggestion { return .init(text: "", words: suggestion, takesTab: true) }
        guard text.hasPrefix("/"), text.hasSuffix(" "), caretOffset == text.utf16.count,
            let command = offer.commands.first(where: { text == "/\($0.name) " })
        else { return .init(text: "", words: composerPlaceholder) }
        return .init(text: text, words: command.hint)
    }
    private var composerPlaceholder: String {
        if thread?.isRunning == true { return followUpBehavior.placeholder }
        if thread?.turns.isEmpty == false { return String(localized: "Follow up…") }
        if let host, !host.isLocal { return String(localized: "Ask \(host.name)…") }
        return offer.commands.isEmpty
            ? String(localized: "Ask anything, @ for tabs")
            : String(localized: "Ask anything, / for commands, @ for tabs and files")
    }
    /// The tab whose page goes with the next prompt, always shown as a chip: the one the chat works in, or in the
    /// panel, before a chat has one, the tab on screen.
    private var pageTab: TabStateModel? {
        guard let model, !(thread?.omitsPage ?? ask.omitsPage(for: chatID)), ask.composers[chatID]?.page == nil else {
            return nil
        }
        let takenOut = (thread?.takenOut ?? ask.takenOut(of: chatID)).tabIDs
        if let thread, !thread.turns.isEmpty, let tab = thread.boundTabID.flatMap(model.askTab),
            !takenOut.contains(tab.id)
        {
            return tab
        }
        return shownWebTab.flatMap { takenOut.contains($0.id) ? nil : $0 }
    }
    private var pageTabID: UUID? { ask.attachedPage(for: chatID)?.tabID ?? pageTab?.id }
    /// The tabs attached beside that page, which one of them may have become since.
    private var attachedTabs: [TabStateModel] {
        let page = pageTabID
        return ask.attachedTabs(for: chatID).compactMap { $0 == page ? nil : model?.askTab($0) }
    }
    /// The page beside the panel. A full Ask tab has none, and a closed panel doesn’t follow it.
    private var shownWebTab: TabStateModel? {
        isFullTab || !isVisible ? nil : model?.browser.shownTab.flatMap { model?.askTab($0.id) }
    }
    private var suggestionRows: [OrbitAskSuggestion] {
        if isCommandQuery { return commandRows }
        guard let mention else { return [] }
        // Before a query, the files show below the first few tabs rather than past them all.
        return switch mention.kind {
        case .tabOrFile:
            tabRows(matching: mention.query).prefix(mention.query.isEmpty && !files.isEmpty ? 4 : .max) + fileRows
        case .command: agentCommandRows(matching: mention.query)
        }
    }
    private func agentCommandRows(matching query: String) -> [OrbitAskSuggestion] {
        // An agent has its commands from the folder it works in.
        if offer.commands.isEmpty, folder == nil, targetHostID == nil {
            return [
                OrbitAskSuggestion(
                    id: "choose-folder", title: String(localized: "Choose a Folder…"),
                    detail: String(localized: "to use its agent's commands and skills"), symbol: "folder",
                    action: .chooseFolder)
            ]
        }
        return HarnessCommand.matching(query, in: offer.commands).map {
            OrbitAskSuggestion(
                id: "/" + $0.name, title: "/" + $0.name, detail: $0.summary, subtitle: $0.hint, symbol: "slash.circle",
                action: .write("/" + $0.name))
        }
    }
    private var fileRows: [OrbitAskSuggestion] {
        files.map { path in
            let parts = path.split(separator: "/")
            return OrbitAskSuggestion(
                id: "@" + path, title: String(parts.last ?? ""), detail: parts.dropLast().joined(separator: "/"),
                symbol: "doc", action: .write(path.contains(" ") ? "@\"\(path)\"" : "@" + path))
        }
    }
    /// The folder on this Mac the chat works in, or a chat started here will.
    private var folder: String? {
        guard let thread else { return startingFolder }
        return thread.hostDeviceID == nil && model != nil && !isShutOut ? thread.workspacePath : nil
    }
    /// The folder to look for a file in, and what for.
    private var fileSearch: [String]? {
        guard let mention, mention.kind == .tabOrFile, let folder else { return nil }
        return [folder, mention.query]
    }
    /// The shown Space's tabs beside the page the prompt goes with already, most recently active first.
    private var attachableTabs: [TabStateModel] {
        guard isVisible, let model, !isShutOut else { return [] }
        let page = pageTabID
        // An agent's own tabs are its work, not something to hand it, though one on screen still shows as the page.
        return (model.browser.shownSpace?.tabs.models ?? [])
            .filter { $0.id != page && $0.placement.isPersons && model.askTab($0.id) != nil }
            .sorted { $0.lastActivatedAt > $1.lastActivatedAt }
    }
    private func tabRows(matching query: String) -> [OrbitAskSuggestion] {
        let tabs = Set(attachableTabs.map(\.id)).subtracting(ask.attachedTabs(for: chatID))
        guard let model, !tabs.isEmpty else { return [] }
        return model.askTabs(matching: query).compactMap { item in
            guard case .switchToTab(let id) = item.action, tabs.contains(id) else { return nil }
            return OrbitAskSuggestion(
                id: item.id, title: item.title, subtitle: item.subtitle, symbol: item.symbol,
                faviconData: item.faviconData, action: .attachTab(id))
        }
    }
    private var commandRows: [OrbitAskSuggestion] {
        guard isCommandQuery, let model else { return [] }
        let filter = String(trimmedPrompt.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
        return OrbitPaletteBrowserCommands.matched(
            query: filter, allowAllWhenEmpty: true, model: model, activeWebPage: nil, onOpenSettings: onOpenSettings
        )
        .map {
            OrbitAskSuggestion(
                id: $0.id, title: $0.title, subtitle: String(localized: "Command"), symbol: $0.symbol,
                shortcut: $0.shortcut, isChecked: $0.isOn, action: .command($0))
        }
    }

    // MARK: - Body

    var body: some View {
        let rows = showsSuggestions || isCommandQuery ? suggestionRows : []
        let commandRow = isCommandQuery ? highlightedRow(in: rows) : nil
        let sendEnabled = isCommandQuery ? commandRow != nil : canSubmitAsk
        let cardShape = RoundedRectangle(cornerRadius: Self.composerCornerRadius, style: .continuous)
        let localFolderPath = askFolder.hostID == nil ? askFolder.path : nil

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

            let hostNotice =
                targetHostID.flatMap { ask.silence(of: $0) }
                ?? (ask.blocker(in: thread) == nil ? ask.sendBlocker(in: thread) : nil)
            if let hostNotice {
                Text(verbatim: hostNotice)
                    .font(.subheadline).foregroundStyle(.secondary)
                    .frame(maxWidth: readingWidth, alignment: .leading)
            }

            if let thread {
                OrbitAskQueuedFollowUpsStrip(ask: ask, threadID: thread.id) {
                    !isShutOut && self.thread?.id == thread.id
                }
                .frame(maxWidth: readingWidth)
            }

            VStack(alignment: .leading, spacing: 8) {
                contextChipRow
                OrbitAskComposerTextView(
                    text: draftBinding, caret: $caret, ghost: ghost, fontSize: Self.composerFontSize,
                    focusRequest: focusRequest, isFocused: $isComposerFocused, isVisible: isVisible,
                    minHeight: Self.minimumComposerTextHeight,
                    onSubmit: { isAlternate in
                        if let open = contextChips.first(where: { $0.id == selectedChipID })?.open { return open() }
                        if thread?.isRunning == true, hasNothingToSend { return }
                        var row = showsSuggestions || isCommandQuery ? highlightedRow(in: suggestionRows) : nil
                        // One written out already is sent.
                        if case .write(trimmedPrompt) = row?.action { row = nil }
                        let steer =
                            thread?.isRunning == true && followUpBehavior.resolved(alternate: isAlternate).steers
                        submitOrStop(activeRow: row, steer: steer)
                    },
                    onSendQueued: {
                        guard let active = thread,
                            ask.sendBlocker(in: active) == nil,
                            let first = ask.visibleQueuedFollowUps(in: active.id).first
                        else { return false }
                        return ask.sendQueuedFollowUp(first.id, in: active.id)
                    },
                    onEscape: handleEscape, onKey: handleKey,
                    onPaste: { thread?.hostDeviceID == nil && pasteAttachmentIfAvailable() }
                )
                .frame(minWidth: 0, maxWidth: .infinity)

                HStack(spacing: 8) {
                    addContextMenu
                    if thread?.hostDeviceID == nil {
                        OrbitAskPermissionMenu(ask: ask, chatID: thread?.id, folder: askFolder)
                    }
                    Spacer(minLength: 4)
                    modelControls
                    submitButton(activeRow: commandRow, sendEnabled: sendEnabled)
                }
            }
            .padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 8)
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
                    let dropdownShape = RoundedRectangle(cornerRadius: 16, style: .continuous)
                    OrbitAskSuggestionList(rows: rows, selectedID: $selectedRowID, onSelect: executeRow)
                        .frame(maxWidth: readingWidth)
                        .clipShape(dropdownShape)
                        .background { Color.clear.orbitFloatingSurface(in: dropdownShape, prominence: nil) }
                        .offset(y: presentsCommandListBelow ? (composerCardHeight + 6) : -(composerCardHeight + 6))
                        .transition(.opacity)
                }
            }
            .zIndex(1)
        }
        .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 10)
        .frame(minWidth: 0, maxWidth: .infinity)
        .sheet(item: $browsedMac) { OrbitAskFolderBrowser(ask: ask, mac: $0, onChoose: choose) }
        .onChange(of: quoting.sends) { submitAsk() }
        .onChange(of: draftText) { _, _ in
            // Escape holds for the rest of the word it was pressed in.
            suggestionsDismissed = suggestionsDismissed && mention != nil
            selectedRowID = nil
            selectedChipID = nil
        }
        .onChange(of: isComposerFocused) { _, focused in
            guard focused else { return }
            suggestionsDismissed = false
            scheduleComposerPrewarm()
        }
        .onChange(of: model?.browser.shownSpace?.id) { _, _ in
            selectedRowID = nil
            ask.cancelScheduledPrewarm(clearDraftReservation: true)
        }
        .onChange(of: isShutOut) {
            if isShutOut { ask.cancelScheduledPrewarm(clearDraftReservation: true) }
        }
        .onChange(of: chatID) { _, _ in
            selectedRowID = nil
            selectedChipID = nil
            if isVisible, thread?.hostDeviceID == nil { scheduleComposerPrewarm() }
        }
        // Another agent, folder or permission starts another process, with commands of its own.
        .onChange(of: [folder, resolvedModelSelection.providerID, "\(ask.permissions)"]) { _, _ in
            if isComposerFocused { scheduleComposerPrewarm() }
        }
        .onDisappear { ask.cancelScheduledPrewarm() }
        .task(id: localFolderPath) {
            guard let path = localFolderPath else {
                cachedFolderProbe = FolderProbe(path: nil, exists: true, isGitRepo: false)
                return
            }
            if path.isEmpty {
                cachedFolderProbe = FolderProbe(path: path, exists: false, isGitRepo: false)
                return
            }
            let probe = await Task.detached(priority: .utility) {
                Self.probeFolder(at: path)
            }.value
            if !Task.isCancelled { cachedFolderProbe = probe }
        }
        .task(id: fileSearch) {
            guard let fileSearch else {
                files = []
                return
            }
            let found = await WorkspaceFileSearch.shared.files(matching: fileSearch[1], in: fileSearch[0])
            if !Task.isCancelled { files = found }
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

    private static func presentPanel(
        title: String? = nil, prompt: String, canChooseFiles: Bool, canChooseDirectories: Bool,
        allowsMultipleSelection: Bool = false, canCreateDirectories: Bool = false,
        startingAt path: String? = nil, onOK: @escaping ([URL]) -> Void
    ) {
        let panel = NSOpenPanel()
        if let title { panel.title = title }
        panel.prompt = prompt
        panel.canChooseFiles = canChooseFiles
        panel.canChooseDirectories = canChooseDirectories
        panel.allowsMultipleSelection = allowsMultipleSelection
        panel.canCreateDirectories = canCreateDirectories
        if let path, !path.isEmpty { panel.directoryURL = URL(fileURLWithPath: path, isDirectory: true) }
        let handler: (NSApplication.ModalResponse) -> Void = { if $0 == .OK { onOK(panel.urls) } }
        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: handler)
        } else {
            panel.begin(completionHandler: handler)
        }
    }

    static func pickLocalFolder(startingAt currentPath: String?, completion: @escaping (String) -> Void) {
        presentPanel(
            title: String(localized: "Choose a Folder"), prompt: String(localized: "Select Folder"),
            canChooseFiles: false, canChooseDirectories: true, canCreateDirectories: true, startingAt: currentPath
        ) { if let url = $0.first { completion(url.path) } }
    }

    /// Whether the chat a choice was made for is still the one shown, on the same Mac (and turn, when requested).
    private func originCheck(matchLastTurn: Bool = false) -> (id: UUID?, isCurrent: () -> Bool) {
        let originID = composerID()
        let originThread = originID.flatMap(ask.thread)
        let (originHost, originTurn) = (originThread?.hostDeviceID, originThread?.turns.last?.id)
        return (
            originID,
            {
                let liveID = composerID()
                let liveThread = liveID.flatMap(ask.thread)
                return liveID == originID && liveThread?.hostDeviceID == originHost
                    && (!matchLastTurn || liveThread?.turns.last?.id == originTurn)
            }
        )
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

    nonisolated private static func writeTempImage(png: Data? = nil, tiff: Data?, named filename: String) -> URL? {
        let data = png ?? tiff.flatMap { NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) }
        return data.flatMap { writeTempAttachment($0, named: filename) }
    }

    /// Single `+` menu consolidating files, workspace folder, and current page context.
    private var addContextMenu: some View {
        let isLocal = thread?.hostDeviceID == nil
        let attached = ask.attachedPage(for: chatID)
        return Menu {
            Group {
                if isLocal {
                    Button("Attach Files…", systemImage: "paperclip", action: chooseAttachments)
                    Button("Capture Screen Area…", systemImage: "viewfinder", action: captureScreenArea)
                }
                Menu("Folder", systemImage: "folder") { folderChoices }
                if isLocal {
                    if let path = folder {
                        Button("Reveal Folder in Finder", systemImage: "arrow.up.forward.square") {
                            NSWorkspace.shared.activateFileViewerSelecting([
                                URL(fileURLWithPath: path, isDirectory: true)
                            ])
                        }
                    }
                    if let shownWebTab {
                        let isAttached = (attached?.tabID ?? pageTab?.id) == shownWebTab.id
                        Divider()
                        Button(
                            isAttached ? "Detach Current Page" : "Attach Current Page",
                            systemImage: isAttached ? "xmark.circle" : "doc.text"
                        ) { if isAttached { removePage() } else { attachPage(of: shownWebTab) } }
                    }
                    let tabs = attachableTabs
                    if !tabs.isEmpty {
                        let attachedTabs = ask.attachedTabs(for: chatID)
                        Menu("Attach Tab", systemImage: "square.on.square") {
                            ForEach(tabs, id: \.id) { tab in
                                Button(
                                    tab.displayTitle,
                                    systemImage: attachedTabs.contains(tab.id) ? "checkmark" : "globe"
                                ) { toggleTab(tab.id) }
                            }
                            .labelStyle(.titleAndIcon)
                        }
                    }
                }
            }
            .labelStyle(.titleAndIcon)
        } label: {
            Label("Add Context", systemImage: "plus").labelStyle(.iconOnly)
        }
        .menuStyle(.button).buttonStyle(.borderless).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel("Add Context")
        .help("Attach files, folder, or current page")
    }

    /// Where the chat works, or one started here will.
    private var askFolder: AskFolder {
        AskFolder(hostID: thread?.hostDeviceID, path: thread == nil ? startingFolder : thread?.workspacePath)
    }

    private var folderChoices: some View {
        OrbitAskFolderChoices(
            ask: ask, selected: askFolder, isRunning: thread?.isRunning == true, onSelect: choose,
            chatID: thread?.id, onChooseOther: { chooseOtherFolder(on: $0) })
    }

    /// Looks on this Mac unless `mac` is another.
    private func chooseOtherFolder(on mac: BrowserAskHost? = nil) {
        if let mac, !mac.isLocal {
            browsedMac = mac
            return
        }
        Self.pickLocalFolder(startingAt: folder) { choose(AskFolder(path: $0)) }
    }

    /// Has the chat work in `chosen`. The person's own choice lets agents work there.
    private func choose(_ chosen: AskFolder) {
        guard chosen.hostID == nil, let path = chosen.path else {
            return ask.setFolder(chosen, for: ensureActiveThread().id)
        }
        let origin = originCheck()
        Task {
            guard let approved = await OhmWorkspaceService().approveUserSelectedFolder(path) else {
                BrowserNoticeCenter.shared.post(
                    .failure(String(localized: "Agents can’t work in “\(chosen.name)”. Choose a folder inside it.")))
                return
            }
            if origin.isCurrent() { ask.setFolder(AskFolder(path: approved), for: ensureActiveThread().id) }
        }
    }

    /// The folder a chat started here works in.
    private var startingFolder: String? {
        guard let model, !isShutOut else { return nil }
        return ask.startingFolder(in: model.browser.shownSpace?.id)
    }

    /// Everything the next prompt goes with, in the order the arrows go through it.
    private var contextChips: [ContextChip] {
        let id = chatID
        var chips: [ContextChip] = []
        let folder = askFolder
        let mac = ask.hosts.count > 1 ? host : nil
        if let path = folder.path {
            let isThere = folder.hostID != nil || cachedFolderProbe.path != path || cachedFolderProbe.exists
            chips.append(
                ContextChip(
                    id: "folder",
                    title: isThere ? ask.name(of: folder) : String(localized: "\(ask.name(of: folder)) (Missing)"),
                    site: mac?.name ?? "",
                    icon: isThere ? .folder(ask.entry(of: folder)) : .symbol("folder.badge.questionmark"),
                    remove: { ask.setFolder(AskFolder(hostID: folder.hostID), for: ensureActiveThread().id) }))
        } else if let mac {
            chips.append(ContextChip(id: "folder", title: mac.name, icon: .symbol(mac.symbol), remove: nil))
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
                    ContextChip(id: "page", title: page.displayTitle, icon: .symbol("doc.text"), remove: removePage))
            }
        }
        chips += attachedTabs.map { tab in ContextChip(page: tab, title: tab.displayTitle) { toggleTab(tab.id) } }
        chips += quotes.map { quote in
            ContextChip(
                id: quote.id.uuidString, title: quote.label, icon: .symbol("text.quote"), truncation: .tail,
                quote: quote, open: { quoting.go(to: quote) },
                remove: { ask.setQuotes(quotes.filter { $0.id != quote.id }, for: id) })
        }
        chips += attachments.map { file in
            ContextChip(id: file.id.uuidString, title: file.filename, icon: .symbol(file.symbolName)) {
                ask.setAttachments(attachments.filter { $0.id != file.id }, for: id)
            }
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
        let content = HStack(spacing: 4) {
            switch chip.icon {
            case .symbol(let name): Image(systemName: name)
            case .folder(let entry): OrbitAskFolderIcon(entry: entry, size: 13)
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
        .lineLimit(1).frame(maxWidth: chip.site.isEmpty ? 180 : 240)
        .fixedSize(horizontal: false, vertical: true)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        return HStack(spacing: 4) {
            if chip.id == "folder" {
                Menu {
                    Group {
                        folderChoices
                        if askFolder.path != nil {
                            Divider()
                            if canMoveToWorktree {
                                Button("Move to Worktree", systemImage: "arrow.triangle.branch", action: moveToWorktree)
                                    .disabled(isMovingToWorktree)
                            }
                            Button("Folder Settings…", systemImage: "gearshape") { onEditFolder(askFolder) }
                        }
                    }
                    .labelStyle(.titleAndIcon)
                } label: {
                    content
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                .task { await ask.hearFolders() }
            } else if let open = chip.open {
                Button(action: open) { content }.buttonStyle(.plain)
            } else {
                content
            }
            if let quote = chip.quote {
                let commentLabel = quote.comment == nil ? "Add Comment" : "Edit Comment"
                Button {
                    quoting.edit(quote)
                } label: {
                    Image(systemName: "pencil")
                }
                .buttonStyle(.plain).help(commentLabel).accessibilityLabel(commentLabel)
                .ohmPopover(isPresented: quoting.isCommenting(on: quote.id), arrowEdge: .top) {
                    OrbitAskQuoteCommentView(quoting: quoting)
                }
            }
            if let remove = chip.remove {
                Button(action: remove) { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).accessibilityLabel("Remove \(chip.title)")
            }
        }
        .font(.subheadline)
        .foregroundStyle(isSelected ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
        .padding(.horizontal, 8).frame(height: 22)
        .background(isSelected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.fill.tertiary), in: Capsule())
        .help(chip.isPage ? "Ask can see this page" : chip.quote?.text ?? "")
        .id(chip.id)
    }

    /// Takes the page out of this chat, which then says nothing about it until it is attached again.
    private func removePage() {
        let tabID = pageTabID
        ask.setAttachedPage(nil, for: chatID)
        ask.setOmitsPage(
            true, tabID: tabID, address: tabID.flatMap { model?.askPageContext($0)?.address }, for: chatID)
    }

    private func attachPage(of tab: TabStateModel) {
        ask.setAttachedPage(nil, for: chatID)
        ask.setOmitsPage(
            false, tabID: tab.id, address: model?.askPageContext(tab.id)?.address, for: chatID)
        if pageTab?.id != tab.id { ask.setAttachedPage(model?.askPageContext(tab.id), for: chatID) }
    }

    private func toggleTab(_ id: UUID) {
        let tabs = ask.attachedTabs(for: chatID)
        ask.setAttachedTabs(tabs.contains(id) ? tabs.filter { $0 != id } : tabs + [id], for: chatID)
    }

    private func attach(_ urls: [URL], to threadID: UUID?) {
        let current = ask.attachments(for: threadID)
        let known = Set(current.map(\.path))
        let added = urls.filter { !known.contains($0.path) }.map { BrowserAskAttachment(fileURL: $0) }
        ask.setAttachments(current + added, for: threadID)
    }

    private func chooseAttachments() {
        let origin = originCheck()
        Self.presentPanel(
            prompt: String(localized: "Attach"), canChooseFiles: true, canChooseDirectories: false,
            allowsMultipleSelection: true
        ) { if origin.isCurrent() { attach($0, to: origin.id) } }
    }

    private func captureScreenArea() {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "Ohm Ask Attachments/\(UUID().uuidString)", directoryHint: .isDirectory)
        let file = folder.appending(path: "Screen Capture.png")
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else {
            BrowserNoticeCenter.shared.post(.failure(String(localized: "Couldn’t prepare screen capture.")))
            return
        }
        pendingImportCount += 1
        let finish = makeAttachmentImportFinisher()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = ["-i", "-r", file.path]
        process.terminationHandler = { completed in
            let didCapture = completed.terminationStatus == 0 && FileManager.default.fileExists(atPath: file.path)
            if !didCapture { try? FileManager.default.removeItem(at: folder) }
            Task { @MainActor in finish(didCapture ? file : nil, didCapture) }
        }
        do {
            try process.run()
        } catch {
            try? FileManager.default.removeItem(at: folder)
            finish(nil, false)
            BrowserNoticeCenter.shared.post(.failure(String(localized: "Couldn’t start screen capture.")))
        }
    }

    private func makeAttachmentImportFinisher() -> @MainActor (URL?, Bool) -> Void {
        let origin = originCheck(matchLastTurn: true)
        return { url, isTemporary in
            var adopted = false
            defer {
                pendingImportCount = max(0, pendingImportCount - 1)
                if !adopted, isTemporary, let url, url.isFileURL {
                    try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
                }
            }
            guard let url, url.isFileURL, model?.selectedSpaceIsLocked != true, origin.isCurrent() else { return }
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
                    let file = Self.writeTempImage(
                        tiff: (object as? NSImage)?.tiffRepresentation, named: "Dropped Image.png")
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
            attach(files, to: chatID)
            return true
        }
        if let text = board.string(forType: .string) {
            guard text.count > Self.longPaste.characters || text.split(separator: "\n").count > Self.longPaste.lines
            else { return false }
            let filename = String(localized: "Pasted Text") + ".txt"
            pendingImportCount += 1
            let finish = makeAttachmentImportFinisher()
            Task.detached(priority: .userInitiated) {
                let file = Self.writeTempAttachment(Data(text.utf8), named: filename)
                await MainActor.run { finish(file, true) }
            }
            return true
        }
        let pngData = board.data(forType: .png)
        let tiffData = pngData == nil ? board.data(forType: .tiff) : nil
        guard pngData != nil || tiffData != nil else { return false }
        pendingImportCount += 1
        let finish = makeAttachmentImportFinisher()
        Task.detached(priority: .userInitiated) {
            let file = Self.writeTempImage(png: pngData, tiff: tiffData, named: "Pasted Image.png")
            await MainActor.run { finish(file, true) }
        }
        return true
    }

    // MARK: - Actions - Commands & Keyboard

    private func highlightedRow(in rows: [OrbitAskSuggestion]) -> OrbitAskSuggestion? {
        guard let activeID = OrbitAskSuggestion.resolvedSelectedID(selectedRowID, in: rows) else { return nil }
        return rows.first { $0.id == activeID }
    }

    private func handleKey(_ key: OrbitAskComposerTextView.Key) -> Bool {
        switch key {
        case .up, .down:
            return moveSuggestion(by: key == .up ? -1 : 1) || recallPrompt(older: key == .up)
        case .left:
            return caretOffset == 0 && selectChip(by: -1)
        case .right:
            return selectedChipID != nil ? selectChip(by: 1) : takeSuggestion()
        case .tab:
            guard showsSuggestions, !isCommandQuery, let row = highlightedRow(in: suggestionRows) else {
                return takeSuggestion() || draftText.isEmpty
            }
            executeRow(row)
            return true
        case .delete:
            guard caretOffset == 0 else { return false }
            guard let chip = contextChips.first(where: { $0.id == selectedChipID }) else { return selectChip(by: -1) }
            selectedChipID = nil
            chip.remove?()
            return true
        }
    }

    private func replaceDraft(_ text: String, caret offset: Int? = nil) {
        caret = offset ?? text.utf16.count
        ask.setDraft(text, for: chatID)
    }

    private func takeSuggestion() -> Bool {
        guard let suggestion else { return false }
        replaceDraft(suggestion)
        return true
    }

    private func moveSuggestion(by delta: Int) -> Bool {
        guard showsSuggestions else { return false }
        let rows = suggestionRows
        guard !rows.isEmpty else { return false }
        selectedRowID = OrbitAskSuggestion.moveSelection(selectedRowID, by: delta, in: rows)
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
        if let thread, suggestion != nil {
            ask.dismissSuggestion(for: thread.id)
            return true
        }
        if let thread, let turn = thread.runningTurn {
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
            turns = ask.chats(in: spaceID).flatMap(\.turns).sorted {
                $0.startedAt < $1.startedAt
            }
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
        replaceDraft(prompt)
        return true
    }

    private func executeRow(_ row: OrbitAskSuggestion) {
        selectedRowID = nil
        switch row.action {
        case .command(let command):
            ask.setDraft("", for: chatID)
            command.action()
        case .attachTab(let id):
            guard let mention else { return }
            var text = draftText
            let offset = text.utf16.distance(from: text.startIndex, to: mention.range.lowerBound)
            text.removeSubrange(mention.range)
            replaceDraft(text, caret: offset)
            if !ask.attachedTabs(for: chatID).contains(id) { toggleTab(id) }
        case .write(let words):
            guard let mention else { return }
            let written = mention.replaced(with: words, in: draftText)
            replaceDraft(written.text, caret: written.caret)
        case .chooseFolder: chooseOtherFolder()
        }
    }

    // MARK: - Actions - Model Controls & Submit

    @ViewBuilder
    private var modelControls: some View {
        let providers = hostProviders
        let selection = resolvedModelSelection
        let effortID =
            (thread.map(ask.selection) ?? ask.defaultSelection(for: askFolder)).effortID
            ?? selection.model?.defaultEffortID
        let resolved = thread?.turns.last?.modelTitle
        let actual = selection.model?.id == "default" ? selection.provider?.models.first { $0.id == resolved } : nil
        let label = actual?.title ?? selection.model?.title ?? selection.provider?.title ?? "Model"
        let activeEffort =
            selection.provider?.isReady == true && (selection.model?.efforts.count ?? 0) > 1
            ? (selection.model?.efforts.first { $0.id == effortID } ?? selection.model?.efforts.first) : nil
        if let remoteHostID = targetHostID, providers.isEmpty {
            if ask.refreshingRemoteHosts.contains(remoteHostID) {
                HStack(spacing: 5) {
                    OrbitQuietProgressRing(size: 12)
                    Text("Loading models…")
                }
                .font(.subheadline).foregroundStyle(.secondary)
            } else {
                Button("Refresh Models", systemImage: "arrow.clockwise") {
                    Task { await ask.refreshRemoteProviders(for: remoteHostID, forceRefresh: true) }
                }
                .buttonStyle(.borderless)
            }
        } else {
            Button {
                showsModels.toggle()
            } label: {
                HStack(spacing: 4) {
                    OrbitProviderIcon(providerID: selection.providerID, fallbackSymbol: selection.symbol)
                    choiceLabel(label)
                }
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showsModels, arrowEdge: .top) {
                OrbitAskModelPicker(
                    providers: providers, selectedProviderID: selection.provider?.id,
                    selectedModelID: selection.model?.id,
                    onSelect: { provider, model in
                        let keepsEffort = model.efforts.contains { $0.id == effortID }
                        choose(model, of: provider, effortID: keepsEffort ? effortID : model.defaultEffortID)
                    },
                    // Only this Mac's providers can sign in from here.
                    onOpenSettings: targetHostID == nil
                        ? onOpenSettings.map { open in
                            { providerID in
                                if let providerID { OrbitSettingsWindowController.shared.focusProvider(providerID) }
                                open(.ask)
                            }
                        } : nil)
            }
            // A reply keeps the model it started with, so the choice is for the next message.
            .help(thread?.isRunning == true ? "Change model for your next message" : "Change model")
            .accessibilityLabel(Text("Model: \(label)"))
            .accessibilityIdentifier("orbit-ask-model-picker")
            if let provider = selection.provider, let model = selection.model, let activeEffort {
                Menu {
                    Picker(
                        "Effort",
                        selection: Binding(
                            get: { activeEffort.id }, set: { choose(model, of: provider, effortID: $0) })
                    ) { ForEach(model.efforts) { Text(verbatim: $0.title).tag($0.id) } }
                    .pickerStyle(.inline)
                } label: {
                    choiceLabel(activeEffort.title)
                }
                .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain).fixedSize()
                .help("Change effort")
                .accessibilityLabel(Text("Effort: \(activeEffort.title)"))
            }
        }
    }

    private func choiceLabel(_ title: String) -> some View {
        HStack(spacing: 4) {
            Text(verbatim: title).lineLimit(1)
            Image(systemName: "chevron.down").imageScale(.small)
        }
        .foregroundStyle(.primary)
        .contentShape(.rect)
    }

    private func choose(_ model: BrowserAskModel, of provider: BrowserAskProvider, effortID: String?) {
        guard !isShutOut else { return }
        ask.setModel(providerID: provider.id, modelID: model.id, effortID: effortID, for: ensureActiveThread().id)
    }

    @ViewBuilder
    private func submitButton(activeRow: OrbitAskSuggestion?, sendEnabled: Bool) -> some View {
        let isRunning = thread?.isRunning == true
        let isStop = isRunning && hasNothingToSend && showsStop
        let isFollowUp = isRunning && !isCommandQuery && !isStop && !hasNothingToSend
        let behavior = followUpBehavior

        Group {
            if isStop {
                Button("Stop", systemImage: "stop.fill") { submitOrStop(activeRow: nil, steer: false) }
                    .buttonStyle(.bordered)
                    .help("Stop (Esc)")
            } else {
                let action = Button {
                    submitOrStop(activeRow: activeRow, steer: isFollowUp && behavior.steers)
                } label: {
                    Image(systemName: isFollowUp ? behavior.symbol : activeRow == nil ? "arrow.up" : "return")
                }
                .accessibilityLabel(
                    isFollowUp
                        ? behavior.actionTitle
                        : activeRow == nil ? String(localized: "Send") : String(localized: "Run")
                )
                .help(
                    isFollowUp
                        ? "\(behavior.actionTitle) (Return) · \(behavior.alternate.actionTitle) (⌘Return)"
                        : String(localized: "Send (Return)"))
                if sendEnabled {
                    action.buttonStyle(.borderedProminent)
                } else {
                    // A disabled prominent button keeps its accent, which reads as ready.
                    action.buttonStyle(.bordered).disabled(true)
                }
            }
        }
        .labelStyle(.iconOnly).fontWeight(.semibold).buttonBorderShape(.circle).controlSize(.large)
    }

    private var canSubmitAsk: Bool {
        !isCommandQuery && !hasNothingToSend && pendingImportCount == 0
            && ask.sendBlocker(in: thread) == nil
    }

    private func submitOrStop(activeRow: OrbitAskSuggestion?, steer: Bool) {
        if thread?.isRunning == true, hasNothingToSend {
            if let thread, let turn = thread.runningTurn { ask.stop(thread.id, turn: turn.id) }
            return
        }
        if let row = activeRow { return executeRow(row) }
        guard canSubmitAsk else { return }
        submitAsk(steer: steer)
    }

    private func scheduleComposerPrewarm() {
        guard let model, !isShutOut, thread?.hostDeviceID == nil, isFullTab || isVisible else {
            return ask.cancelScheduledPrewarm(clearDraftReservation: isShutOut)
        }
        ask.schedulePrewarm(
            threadID: thread?.id, spaceID: thread?.spaceID ?? model.browser.shownSpace?.id, isPrivateSpace: false,
            isSpaceLocked: false)
    }

    private var canMoveToWorktree: Bool {
        guard askFolder.hostID == nil, let path = askFolder.path, thread?.isRunning != true else { return false }
        return cachedFolderProbe.path == path && cachedFolderProbe.isGitRepo
    }

    nonisolated private static func probeFolder(at path: String) -> FolderProbe {
        var isDirectory: ObjCBool = false
        let exists =
            path.hasPrefix("/") && FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
            && isDirectory.boolValue
        let isGitRepo = exists && isGitRepository(at: path)
        return FolderProbe(path: path, exists: exists, isGitRepo: isGitRepo)
    }

    nonisolated private static func isGitRepository(at path: String) -> Bool {
        guard !path.isEmpty else { return false }
        var current = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        while true {
            if FileManager.default.fileExists(atPath: current.appendingPathComponent(".git").path) { return true }
            let parent = current.deletingLastPathComponent()
            if parent.path == current.path { return false }
            current = parent
        }
    }

    private func moveToWorktree() {
        guard askFolder.hostID == nil, let repoPath = askFolder.path, !isMovingToWorktree else { return }
        let origin = originCheck()
        let title = thread?.title
        isMovingToWorktree = true
        Task {
            defer { isMovingToWorktree = false }
            do {
                let created = try await AgentWorktreeManager.createWorktree(
                    repoPath: repoPath, taskID: UUID(), title: title)
                let setupResult = await OhmHooksEngine().runWorktreeSetupScript(
                    in: created.path, repoRoot: repoPath)
                let approved = await OhmWorkspaceService().approveUserSelectedFolder(created.path) ?? created.path
                if let targetID = origin.id, ask.thread(targetID) != nil {
                    ask.setFolder(AskFolder(path: approved), for: targetID)
                } else if origin.isCurrent() {
                    ask.setFolder(AskFolder(path: approved), for: ensureActiveThread().id)
                }
                let message =
                    setupResult.succeeded
                    ? String(localized: "Moved to worktree \(created.branch)")
                    : String(localized: "Moved to worktree \(created.branch) (setup exited \(setupResult.exitCode))")
                BrowserNoticeCenter.shared.post(
                    BrowserNotice(message: message, systemImage: "arrow.triangle.branch"))
            } catch {
                BrowserNoticeCenter.shared.post(.failure(error.localizedDescription))
            }
        }
    }

    private func submitAsk(steer: Bool = false) {
        quoting.save()
        guard canSubmitAsk else { return }
        let (pendingID, typedPrompt, files, quotes, pageTab) = (chatID, trimmedPrompt, attachments, quotes, pageTab)
        let tabs = attachedTabs.compactMap { model?.askAttachedTab($0.id) }
        let active = ensureActiveThread()
        let prompt =
            typedPrompt.isEmpty && quotes.isEmpty ? String(localized: "What’s in the attached files?") : typedPrompt
        // The chat's own tab already goes with every prompt on this Mac. Any other page is named here, and in the
        // panel becomes the chat's own.
        let isOwnTab = !active.turns.isEmpty && pageTab?.id == active.boundTabID && active.hostDeviceID == nil
        var page = ask.attachedPage(for: active.id)
        if page == nil, !isOwnTab || !tabs.isEmpty { page = pageTab.flatMap { model?.askPageContext($0.id) } }
        if !tabs.isEmpty {
            page = page ?? BrowserAskPageContext(link: nil, title: "")
            page?.sources = tabs
        }
        if !quotes.isEmpty {
            page = page ?? BrowserAskPageContext(link: nil, title: "")
            page?.quotes = quotes
        }
        let boundTabID = isFullTab || active.isRunning || page?.selection != nil ? nil : page?.tabID
        if ask.submit(
            prompt: prompt, steer: steer, in: active.id, page: page, attachments: files, boundTabID: boundTabID)
        {
            ask.setDraft("", for: active.id)
            ask.setAttachments([], for: pendingID)
            ask.setQuotes([], for: pendingID)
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

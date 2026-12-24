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

    private var attachments: [BrowserAskAttachment] { ask.attachments(for: composerID()) }
    private var quotes: [ChatQuote] { ask.quotes(for: composerID()) }
    private var draftText: String { ask.draft(for: composerID()) }
    private var hasNothingToSend: Bool { trimmedPrompt.isEmpty && attachments.isEmpty && quotes.isEmpty }
    private var trimmedPrompt: String { draftText.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var draftBinding: Binding<String> {
        Binding(
            get: { ask.draft(for: composerID()) },
            set: { ask.setDraft($0, for: composerID()) }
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
    /// What the chat's agent offers, while its Space lets anything be asked there.
    private var offer: AskOffer {
        guard let model, !model.browser.isPrivateBrowsing, !model.selectedSpaceIsLocked,
            ask.sendBlocker(in: thread) == nil
        else { return .init() }
        return ask.offer(for: thread?.id)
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
        if !(thread?.turns.isEmpty ?? true) {
            return String(localized: "Follow up…")
        }
        if let host, !host.isLocal {
            return String(localized: "Ask \(host.name)…")
        }
        return offer.commands.isEmpty
            ? String(localized: "Ask anything, @ for tabs")
            : String(localized: "Ask anything, / for commands, @ for tabs and files")
    }
    /// The tab whose page goes with the next prompt, always shown as a chip: the one the chat works in, or in the
    /// panel, before a chat has one, the tab on screen.
    private var pageTab: TabStateModel? {
        guard let model, !ask.omitsPage(for: composerID()), ask.composers[composerID()]?.page == nil else {
            return nil
        }
        let takenOut = ask.takenOut(of: composerID()).tabIDs
        if let thread, !thread.turns.isEmpty, let tab = thread.boundTabID.flatMap(model.askTab),
            !takenOut.contains(tab.id)
        {
            return tab
        }
        return shownWebTab.flatMap { takenOut.contains($0.id) ? nil : $0 }
    }
    private var pageTabID: UUID? { ask.attachedPage(for: composerID())?.tabID ?? pageTab?.id }
    /// The tabs attached beside that page, which one of them may have become since.
    private var attachedTabs: [TabStateModel] {
        let page = pageTabID
        return ask.attachedTabs(for: composerID()).compactMap { $0 == page ? nil : model?.askTab($0) }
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
        guard thread.hostDeviceID == nil, model?.browser.isPrivateBrowsing == false,
            model?.selectedSpaceIsLocked == false
        else { return nil }
        return thread.workspacePath
    }
    /// The folder to look for a file in, and what for.
    private var fileSearch: [String]? {
        guard let mention, mention.kind == .tabOrFile, let folder else { return nil }
        return [folder, mention.query]
    }
    /// The shown Space's tabs beside the page the prompt goes with already.
    private var attachableTabs: [TabStateModel] {
        guard isVisible, let model, !model.browser.isPrivateBrowsing, !model.selectedSpaceIsLocked else { return [] }
        let page = pageTabID
        // An agent's own tabs are its work, not something to hand it, though one on screen still shows as the page.
        return (model.browser.shownSpace?.tabs.models ?? []).filter {
            $0.id != page && $0.placement.isPersons && model.askTab($0.id) != nil
        }
    }
    private func tabRows(matching query: String) -> [OrbitAskSuggestion] {
        let tabs = Set(attachableTabs.map(\.id)).subtracting(ask.attachedTabs(for: composerID()))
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
            query: filter,
            allowAllWhenEmpty: true,
            model: model,
            activeWebPage: nil,
            onOpenSettings: onOpenSettings
        )
        .map {
            OrbitAskSuggestion(
                id: $0.id, title: $0.title, subtitle: String(localized: "Command"), symbol: $0.symbol,
                shortcut: $0.shortcut, isChecked: $0.isOn, action: .command($0))
        }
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
            } else if ask.blocker(in: thread) == nil, let reason = ask.sendBlocker(in: thread) {
                Text(verbatim: reason)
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
                    ghost: ghost,
                    fontSize: Self.composerFontSize,
                    focusRequest: focusRequest,
                    isFocused: $isComposerFocused,
                    isVisible: isVisible,
                    minHeight: Self.minimumComposerTextHeight,
                    onSubmit: { steer in
                        if let open = contextChips.first(where: { $0.id == selectedChipID })?.open { return open() }
                        if thread?.isRunning == true, hasNothingToSend { return }
                        var row = showsSuggestions || isCommandQuery ? highlightedRow(in: suggestionRows) : nil
                        // One written out already is sent.
                        if case .write(trimmedPrompt) = row?.action { row = nil }
                        submitOrStop(activeRow: row, steer: steer)
                    },
                    onSendQueued: {
                        guard let active = thread,
                            ask.sendBlocker(in: active) == nil,
                            let first = ask.visibleQueuedFollowUps(in: active.id).first
                        else { return false }
                        return ask.sendQueuedFollowUp(first.id, in: active.id)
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
                    addContextMenu
                    if thread?.hostDeviceID == nil {
                        OrbitAskPermissionMenu(ask: ask, chatID: thread?.id, folder: askFolder)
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
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 10)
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
        .onChange(of: composerID()) { _, _ in
            selectedRowID = nil
            selectedChipID = nil
            if isVisible, thread?.hostDeviceID == nil {
                scheduleComposerPrewarm()
            }
        }
        // Another agent, folder or permission starts another process, with commands of its own.
        .onChange(of: [folder, resolvedModelSelection.providerID, "\(ask.permissions)"]) { _, _ in
            if isComposerFocused { scheduleComposerPrewarm() }
        }
        .onDisappear {
            ask.cancelScheduledPrewarm()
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

    private static func folderPanel(startingAt path: String?) -> NSOpenPanel {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Choose a Folder")
        panel.prompt = String(localized: "Select Folder")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        if let path, !path.isEmpty { panel.directoryURL = URL(fileURLWithPath: path, isDirectory: true) }
        return panel
    }

    private static func present(_ panel: NSOpenPanel, onOK: @escaping ([URL]) -> Void) {
        let handler: (NSApplication.ModalResponse) -> Void = { if $0 == .OK { onOK(panel.urls) } }
        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: handler)
        } else {
            panel.begin(completionHandler: handler)
        }
    }

    static func pickLocalFolder(startingAt currentPath: String?, completion: @escaping (String) -> Void) {
        present(folderPanel(startingAt: currentPath)) { urls in
            if let url = urls.first { completion(url.path) }
        }
    }

    /// Whether the chat a choice was made for is still the one shown, on the same Mac.
    private func originCheck() -> () -> Bool {
        let origin = composerID()
        let host = origin.flatMap(ask.thread)?.hostDeviceID
        return { composerID() == origin && origin.flatMap(ask.thread)?.hostDeviceID == host }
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
        let attached = ask.attachedPage(for: composerID())
        return Menu {
            Group {
                if isLocal {
                    Button("Attach Files…", systemImage: "paperclip", action: chooseAttachments)
                    folderButton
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
                        ) {
                            if isAttached { removePage() } else { attachPage(of: shownWebTab) }
                        }
                    }
                    let tabs = attachableTabs
                    if !tabs.isEmpty {
                        let attachedTabs = ask.attachedTabs(for: composerID())
                        Menu("Attach Tab", systemImage: "square.on.square") {
                            ForEach(tabs, id: \.id) { tab in
                                Button(
                                    tab.displayTitle, systemImage: attachedTabs.contains(tab.id) ? "checkmark" : "globe"
                                ) { toggleTab(tab.id) }
                            }
                            .labelStyle(.titleAndIcon)
                        }
                    }
                } else {
                    folderButton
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

    private var folderButton: some View {
        Menu("Folder", systemImage: "folder") { folderChoices }
    }

    /// Where the chat works, or one started here will.
    private var askFolder: AskFolder {
        AskFolder(hostID: thread?.hostDeviceID, path: thread == nil ? startingFolder : thread?.workspacePath)
    }

    private var folderChoices: some View {
        OrbitAskFolderChoices(
            ask: ask, selected: askFolder, isRunning: thread?.isRunning == true, onSelect: choose,
            chatID: thread?.id,
            onChooseOther: { chooseOtherFolder(on: $0) })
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
        let isOriginCurrent = originCheck()
        Task {
            guard let approved = await OhmWorkspaceService().approveUserSelectedFolder(path) else {
                BrowserNoticeCenter.shared.post(
                    .failure(String(localized: "Agents can’t work in “\(chosen.name)”. Choose a folder inside it.")))
                return
            }
            if isOriginCurrent() { ask.setFolder(AskFolder(path: approved), for: ensureActiveThread().id) }
        }
    }

    /// The folder a chat started here works in.
    private var startingFolder: String? {
        guard let browser = model?.browser, !browser.isPrivateBrowsing, model?.selectedSpaceIsLocked == false else {
            return nil
        }
        return ask.startingFolder(in: browser.shownSpace?.id)
    }

    /// Everything the next prompt goes with, in the order the arrows go through it.
    private var contextChips: [ContextChip] {
        let id = composerID()
        var chips: [ContextChip] = []
        let folder = askFolder
        let mac = ask.hosts.count > 1 ? host : nil
        if let path = folder.path {
            let isThere = folder.hostID != nil || AskSessionStore.isFolder(path)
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
                    ContextChip(
                        id: "page", title: page.displayTitle, icon: .symbol("doc.text"), remove: removePage))
            }
        }
        for tab in attachedTabs {
            chips.append(ContextChip(page: tab, title: tab.displayTitle) { toggleTab(tab.id) })
        }
        for quote in quotes {
            chips.append(
                ContextChip(
                    id: quote.id.uuidString, title: quote.label, icon: .symbol("text.quote"), truncation: .tail,
                    quote: quote, open: { quoting.go(to: quote) },
                    remove: { ask.setQuotes(quotes.filter { $0.id != quote.id }, for: id) }))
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
        .lineLimit(1)
        .frame(maxWidth: chip.site.isEmpty ? 180 : 240)
        .fixedSize(horizontal: false, vertical: true)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        return HStack(spacing: 4) {
            if chip.id == "folder" {
                Menu {
                    folderChoices
                    if askFolder.path != nil {
                        Divider()
                        Button("Folder Settings…", systemImage: "gearshape") { onEditFolder(askFolder) }
                    }
                } label: {
                    content
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .labelStyle(.titleAndIcon)
                .task { await ask.hearFolders() }
            } else if let open = chip.open {
                Button(action: open) { content }.buttonStyle(.plain)
            } else {
                content
            }
            if let quote = chip.quote {
                Button {
                    quoting.edit(quote)
                } label: {
                    Image(systemName: "pencil")
                }
                .buttonStyle(.plain)
                .help(quote.comment == nil ? "Add Comment" : "Edit Comment")
                .accessibilityLabel(quote.comment == nil ? "Add Comment" : "Edit Comment")
                .ohmPopover(isPresented: quoting.isCommenting(on: quote.id), arrowEdge: .top) {
                    OrbitAskQuoteCommentView(quoting: quoting)
                }
            }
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
        .help(chip.isPage ? "Ask can see this page" : chip.quote?.text ?? "")
        .id(chip.id)
    }

    /// Takes the page out of this chat, which then says nothing about it until it is attached again.
    private func removePage() {
        let tabID = pageTabID
        ask.setAttachedPage(nil, for: composerID())
        ask.setOmitsPage(
            true, tabID: tabID, address: tabID.flatMap { model?.askPageContext($0)?.address }, for: composerID())
    }

    private func attachPage(of tab: TabStateModel) {
        ask.setAttachedPage(nil, for: composerID())
        ask.setOmitsPage(
            false, tabID: tab.id, address: model?.askPageContext(tab.id)?.address, for: composerID())
        if pageTab?.id != tab.id { ask.setAttachedPage(model?.askPageContext(tab.id), for: composerID()) }
    }

    private func toggleTab(_ id: UUID) {
        let tabs = ask.attachedTabs(for: composerID())
        ask.setAttachedTabs(tabs.contains(id) ? tabs.filter { $0 != id } : tabs + [id], for: composerID())
    }

    private func attach(_ urls: [URL], to threadID: UUID?) {
        let current = ask.attachments(for: threadID)
        let known = Set(current.map(\.path))
        let added = urls.filter { !known.contains($0.path) }.map { BrowserAskAttachment(fileURL: $0) }
        ask.setAttachments(current + added, for: threadID)
    }

    private func chooseAttachments() {
        let originID = composerID()
        let isOriginCurrent = originCheck()
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.prompt = String(localized: "Attach")
        Self.present(panel) { urls in
            if isOriginCurrent() { attach(urls, to: originID) }
        }
    }

    private func makeAttachmentImportFinisher() -> @MainActor (URL?, Bool) -> Void {
        let origin = (
            id: composerID(),
            host: thread?.hostDeviceID,
            lastTurn: thread?.turns.last?.id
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
            let liveID = composerID()
            let liveThread = liveID.flatMap { ask.thread($0) }
            guard liveID == origin.id,
                liveThread?.hostDeviceID == origin.host,
                liveThread?.turns.last?.id == origin.lastTurn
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
            attach(files, to: composerID())
            return true
        }
        if let text = board.string(forType: .string) {
            guard text.count > Self.longPaste.characters || text.split(separator: "\n").count > Self.longPaste.lines,
                let file = Self.writeTempAttachment(Data(text.utf8), named: String(localized: "Pasted Text") + ".txt")
            else { return false }
            attach([file], to: composerID())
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

    private func takeSuggestion() -> Bool {
        guard let suggestion else { return false }
        caret = suggestion.utf16.count
        ask.setDraft(suggestion, for: composerID())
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
        caret = prompt.utf16.count
        ask.setDraft(prompt, for: composerID())
        return true
    }

    private func executeRow(_ row: OrbitAskSuggestion) {
        selectedRowID = nil
        switch row.action {
        case .command(let command):
            ask.setDraft("", for: composerID())
            command.action()
        case .attachTab(let id):
            guard let mention else { return }
            var text = draftText
            caret = text.utf16.distance(from: text.startIndex, to: mention.range.lowerBound)
            text.removeSubrange(mention.range)
            ask.setDraft(text, for: composerID())
            if !ask.attachedTabs(for: composerID()).contains(id) { toggleTab(id) }
        case .write(let words):
            guard let mention else { return }
            let written = mention.replaced(with: words, in: draftText)
            caret = written.caret
            ask.setDraft(written.text, for: composerID())
        case .chooseFolder: chooseOtherFolder()
        }
    }

    // MARK: - Actions - Model Controls & Submit

    @ViewBuilder
    private var modelControls: some View {
        let providers = hostProviders
        let chosen = thread.map(ask.selection) ?? ask.defaultSelection(for: askFolder)
        let selection = resolvedModelSelection
        let providerID = selection.providerID
        let provider = selection.provider
        let model = selection.model
        let effortID = chosen.effortID ?? model?.defaultEffortID
        let resolved = thread?.turns.last?.modelTitle
        let actual = model?.id == "default" ? provider?.models.first { $0.id == resolved } : nil
        let label = actual?.title ?? model?.title ?? provider?.title ?? "Model"
        let activeEffort =
            (provider?.isReady == true && (model?.efforts.count ?? 0) > 1)
            ? (model?.efforts.first(where: { $0.id == effortID }) ?? model?.efforts.first)
            : nil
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
            Button {
                showsModels.toggle()
            } label: {
                HStack(spacing: 4) {
                    OrbitProviderIcon(providerID: providerID, fallbackSymbol: selection.symbol)
                    choiceLabel(label)
                }
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showsModels, arrowEdge: .top) {
                OrbitAskModelPicker(
                    providers: providers, selectedProviderID: provider?.id, selectedModelID: model?.id,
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
            if let provider, let model, let activeEffort {
                Menu {
                    Picker(
                        "Effort",
                        selection: Binding(
                            get: { activeEffort.id }, set: { choose(model, of: provider, effortID: $0) })
                    ) {
                        ForEach(model.efforts) { Text(verbatim: $0.title).tag($0.id) }
                    }
                    .pickerStyle(.inline)
                } label: {
                    choiceLabel(activeEffort.title)
                }
                .menuStyle(.button)
                .menuIndicator(.hidden)
                .buttonStyle(.plain)
                .fixedSize()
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
        guard canChangeModel else { return }
        ask.setModel(providerID: provider.id, modelID: model.id, effortID: effortID, for: ensureActiveThread().id)
    }

    private var canChangeModel: Bool {
        model?.selectedSpaceIsLocked != true && model?.browser.isPrivateBrowsing != true
    }

    @ViewBuilder
    private func submitButton(activeRow: OrbitAskSuggestion?, sendEnabled: Bool) -> some View {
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

    private func sendButton(activeRow: OrbitAskSuggestion?, queues: Bool) -> some View {
        Button {
            submitOrStop(activeRow: activeRow, steer: false)
        } label: {
            Image(systemName: queues ? "text.append" : activeRow == nil ? "arrow.up" : "return")
        }
        .accessibilityLabel(queues ? "Queue follow-up" : activeRow == nil ? "Send" : "Run")
        .help(queues ? "Queue follow-up (Return) · Steer now (⌘Return)" : "Send (Return)")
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
        quoting.save()
        guard canSubmitAsk else { return }
        let pendingID = composerID()
        let typedPrompt = trimmedPrompt
        let files = attachments
        let quotes = quotes
        let pageTab = pageTab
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

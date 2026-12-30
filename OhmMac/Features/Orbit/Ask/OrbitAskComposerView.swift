import AppKit
import OhmAgentRuntime
import OhmCore
import OhmDeviceLink
import OhmPageProbe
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
    private static let composerCornerRadius: CGFloat = 20
    private static let maxContextChipRowHeight: CGFloat = 22 * 3 + 6 * 2

    // MARK: - Types

    private typealias ModelSelection = (
        providerID: String?, provider: BrowserAskProvider?, model: BrowserAskModel?, symbol: String, modelLabel: String
    )

    private struct ComposerIdentity: Hashable {
        let chatID: UUID?
        let draftRevision: Int
    }

    private struct FolderProbe: Equatable, Sendable {
        let path: String?
        let exists: Bool
        let isGitRepo: Bool
    }

    /// The document of a local dev page whose errors the field offers to fix.
    private struct ErrorWatch: Equatable {
        let tabID: UUID
        let document: Int
    }

    private struct MentionTabSearchKey: Equatable {
        let spaceID: UUID
        let revision: BrowserSessionRevision
        let query: String
    }

    /// Wraps context chips onto multiple lines while keeping each chip within the container width.
    private struct ChipMaxWidthKey: LayoutValueKey {
        static let defaultValue: CGFloat = .infinity
    }

    private struct ContextChipFlowLayout: Layout {
        // MARK: - Variables

        var spacing: CGFloat = 6
        var lineSpacing: CGFloat = 6

        // MARK: - Actions

        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            let extent = layout(subviews: subviews, width: proposal.width ?? .infinity, origin: nil)
            return CGSize(width: proposal.width ?? extent.width, height: extent.height)
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            _ = layout(subviews: subviews, width: bounds.width, origin: bounds.origin)
        }

        private func layout(subviews: Subviews, width: CGFloat, origin: CGPoint?) -> CGSize {
            var (place, rowHeight, maxX, maxY) = (CGPoint.zero, CGFloat.zero, CGFloat.zero, CGFloat.zero)
            for subview in subviews {
                let chipLimit = min(width, subview[ChipMaxWidthKey.self])
                let ideal = subview.sizeThatFits(.unspecified)
                let size =
                    chipLimit.isFinite && ideal.width > chipLimit
                    ? subview.sizeThatFits(ProposedViewSize(width: chipLimit, height: nil)) : ideal
                let clampedWidth = chipLimit.isFinite ? min(size.width, chipLimit) : size.width
                if place.x > 0, place.x + clampedWidth > width + 0.5 {
                    (place, rowHeight) = (CGPoint(x: 0, y: place.y + rowHeight + lineSpacing), 0)
                }
                let frameSize = CGSize(width: clampedWidth, height: size.height)
                if let origin {
                    subview.place(
                        at: CGPoint(x: origin.x + place.x, y: origin.y + place.y),
                        proposal: ProposedViewSize(frameSize))
                }
                (maxX, maxY) = (max(maxX, place.x + frameSize.width), max(maxY, place.y + frameSize.height))
                (place.x, rowHeight) = (place.x + frameSize.width + spacing, max(rowHeight, frameSize.height))
            }
            return CGSize(width: maxX, height: maxY)
        }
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
        var quote: ChatQuote?
        var help: String?
        var open: (() -> Void)?
        /// Copies what the chip stands for to an agent outside Ohm.
        var copy: (() -> Void)?
        var remove: (() -> Void)?

        var maximumWidth: CGFloat { site.isEmpty ? 180 : 240 }

        /// Keep whole words beside the host. A single long word still gets the native tail ellipsis.
        @MainActor var displayTitle: String {
            guard case .tab = icon else { return title }
            let font = NSFont.preferredFont(forTextStyle: .subheadline)
            let room =
                maximumWidth - 18
                - (site.isEmpty ? 0 : 4 + OrbitFadingTitle.measuredWidth(of: site, font: font))
            guard OrbitFadingTitle.measuredWidth(of: title, font: font) > room else { return title }
            var prefix = ""
            for word in title.split(whereSeparator: \.isWhitespace) {
                if ["|", "-", "–", "—"].contains(word), !prefix.isEmpty { return prefix }
                let next = prefix.isEmpty ? String(word) : prefix + " " + word
                guard OrbitFadingTitle.measuredWidth(of: next + "…", font: font) <= room else { break }
                prefix = next
            }
            return prefix.isEmpty ? title : prefix + "…"
        }

        /// All of what the chip has no room for.
        var fullTitle: String {
            guard case .tab = icon else { return help ?? quote?.text ?? title }
            return title + "\n" + String(localized: "Agents can see this page")
        }
    }

    /// Send, quiet until there is something to send, and Stop.
    private struct SubmitButtonStyle: ButtonStyle {
        private struct Face: View {
            let configuration: Configuration
            let isReady: Bool
            @Environment(\.accessibilityReduceMotion) private var reduceMotion
            @State private var isHovered = false

            var body: some View {
                configuration.label
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(isReady ? Color(nsColor: .windowBackgroundColor) : Color.secondary)
                    .frame(width: 28, height: 28)
                    .background {
                        Circle().fill(.fill.tertiary)
                        Circle().fill(Color(nsColor: .labelColor))
                            .opacity(isReady ? isHovered || configuration.isPressed ? 0.8 : 1 : 0)
                            .scaleEffect(isReady || reduceMotion ? 1 : OhmMotion.entranceScale)
                    }
                    .scaleEffect(configuration.isPressed && !reduceMotion ? 0.94 : 1)
                    .contentShape(.circle)
                    .onHover { isHovered = $0 }
                    .animation(
                        OhmMotion.resolved(OhmMotion.micro, reduceMotion: reduceMotion), value: configuration.isPressed
                    )
                    .animation(OhmMotion.resolved(OhmMotion.hoverFade, reduceMotion: reduceMotion), value: isHovered)
            }
        }

        let isReady: Bool

        func makeBody(configuration: Configuration) -> some View {
            Face(configuration: configuration, isReady: isReady)
        }
    }

    // MARK: - Variables

    let ask: AskSessionStore
    var drafts: OrbitAskDraftState? = nil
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
    let onEditFolder: (AskFolder) -> Void
    let onOpenSettings: ((BrowserSettingsDestination?) -> Void)?
    let onCloseDrawer: (() -> Void)?
    /// The chat shown, or the Space while it has a new one, which is what is written goes by.
    let chatID: UUID?
    /// The same by now, for what took a while.
    let composerID: () -> UUID?
    let ensureActiveThread: () -> BrowserAskThread

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pendingImportCount = 0
    /// Whether Stop takes a click yet, a moment after the one that sent.
    @State private var takesStop = false
    @State private var isDropTargeted = false
    @State private var selectedRowID: String?
    @State private var suggestionsDismissed = false
    @State private var files: [String] = []
    @State private var mentionTabItems: [OrbitPaletteNavigationItem] = []
    @State private var mentionTabResultKey: MentionTabSearchKey?
    @State private var showsFolderPicker = false
    @State private var showsMenuFolderPicker = false
    @State private var showsModels = false
    @State private var showsEffort = false
    @State private var localFocusRequest = 0
    @State private var browsedMac: BrowserAskHost?
    @State private var caret = 0
    @State private var recalledPrompt: Int?
    @State private var selectedChipID: String?
    @State private var contextChipRowHeight: CGFloat = 0
    @State private var composerCardHeight: CGFloat = 0
    @State private var isMovingToWorktree = false
    @State private var devErrors: PageDevToolsErrorSummary?
    @State private var cachedFolderProbe = FolderProbe(path: nil, exists: true, isGitRepo: false)
    @AppStorage(AskFollowUpBehavior.storageKey) private var followUpBehavior = AskFollowUpBehavior.standard

    private var dictation: OhmVoiceDictationController { OhmMenuBarWatcher.shared.dictation }
    private var isDictatingHere: Bool { dictation.isDictatingIntoComposer && dictation.phase.isLive }

    private var attachments: [BrowserAskAttachment] { ask.attachments(for: chatID) }
    private var quotes: [ChatQuote] { ask.quotes(for: chatID) }
    private var elements: [BrowserAskElement] { ask.elements(for: chatID) }
    private var draftText: String { ask.draft(for: chatID) }
    private var trimmedPrompt: String { draftText.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var pageErrors: BrowserAskPageErrors? { ask.pageErrors(for: chatID) }
    private var hasNothingToSend: Bool {
        trimmedPrompt.isEmpty && attachments.isEmpty && quotes.isEmpty && elements.isEmpty && pageErrors == nil
    }
    private var draftBinding: Binding<String> {
        Binding(get: { ask.draft(for: chatID) }, set: { ask.setDraft($0, for: chatID) })
    }
    private var caretOffset: Int { min(caret, draftText.utf16.count) }
    private var isCommandQuery: Bool { trimmedPrompt.hasPrefix(">") }
    private var mention: BrowserAskMention? { BrowserAskMention(in: draftText, caret: caretOffset) }
    private var showsSuggestions: Bool {
        (isCommandQuery || mention != nil) && !suggestionsDismissed && isComposerFocused
    }
    private var targetHostID: UUID? { host?.id }
    private var hostProviders: [BrowserAskProvider] { ask.providers(for: targetHostID) }
    private var resolvedModelSelection: ModelSelection {
        let (pid, mid, _) =
            thread.map(ask.selection)
            ?? drafts?.selection(in: chatID, fallbackFolder: askFolder, ask: ask)
            ?? ask.defaultSelection(for: askFolder)
        let provider =
            ask.provider(pid, for: targetHostID) ?? hostProviders.first(where: \.isReady) ?? hostProviders.first
        let model = provider?.models.first { $0.id == mid } ?? provider?.defaultModel
        return (
            provider?.id ?? pid, provider, model, provider?.symbol ?? "cpu", model?.title ?? provider?.title ?? "Agents"
        )
    }
    /// What the message asks in a side chat, and nothing while there is no chat to ask it beside.
    private var sideQuestion: AskSideQuestion? {
        thread?.hasTurns == true && !isShutOut ? AskSideQuestion(trimmedPrompt) : nil
    }
    /// What the message goes on with in a fork of the chat, and nothing while there is no chat to fork.
    private var fork: AskForkCommand? {
        thread?.hasTurns == true && !isShutOut ? AskForkCommand(trimmedPrompt) : nil
    }
    /// Ohm's own commands, once there is a chat they are about, and then the agent's.
    private var commands: [HarnessCommand] {
        guard thread?.hasTurns == true, !isShutOut else { return offer.commands }
        let own = [AskSideQuestion.command, AskForkCommand.command]
        return own + offer.commands.filter { command in !own.contains { $0.isRun(by: "/" + command.name) } }
    }
    private var resolvedBlocker: BrowserAskReadiness? {
        if let thread { return ask.blocker(in: thread) }
        guard host?.isLocal == true else { return nil }
        let readiness = ask.readiness(of: resolvedModelSelection.providerID ?? ask.defaultProviderID)
        return readiness.canSend ? nil : readiness
    }
    private var resolvedSendBlocker: String? {
        if let thread { return ask.sendBlocker(in: thread) }
        if host?.isLocal == true,
            AskSessionStore.isOnDeviceOnlyProvider(resolvedModelSelection.providerID),
            ask.hasFoundProviders, ask.provider(resolvedModelSelection.providerID) == nil
        {
            return String(
                localized: "On-device Apple Intelligence isn’t available right now. Choose another agent to continue.")
        }
        if let blocker = resolvedBlocker { return blocker.guidance ?? blocker.title }
        if ask.hasLockedAttachedPage(for: chatID) {
            return String(localized: "Unlock the Space this chat uses to go on.")
        }
        guard let host else { return String(localized: "Pair a Mac to use Agents on this device.") }
        return host.isReachable ? nil : String(localized: "\(host.name) is offline.")
    }
    private var isShutOut: Bool { model?.browser.isPrivateBrowsing == true || model?.selectedSpaceIsLocked == true }
    private var offer: AskOffer {
        model == nil || isShutOut || resolvedSendBlocker != nil ? .init() : ask.offer(for: thread?.id)
    }
    private var suggestion: String? { draftText.isEmpty && thread?.isRunning == false ? offer.suggestion : nil }
    /// The local dev page beside the chat, whose errors the field offers to fix. Nil for every other site.
    private var devPage: BrowserPage? {
        guard !isShutOut, host?.isLocal != false, let page = shownWebTab.flatMap({ model?.askPage($0.id) }),
            PageDevToolsScript.isLoopbackDevOrigin(page.live.documentURL), page.offersElements
        else { return nil }
        return page
    }
    private var errorWatch: ErrorWatch? {
        guard let page = devPage, let tabID = shownWebTab?.id else { return nil }
        return ErrorWatch(tabID: tabID, document: page.committedNavigationCount)
    }
    /// The errors the field offers to fix, while it is empty.
    private var offeredErrors: PageDevToolsErrorSummary? {
        guard draftText.isEmpty, pageErrors == nil, thread?.isRunning != true, devPage != nil else { return nil }
        return devErrors
    }
    /// Says what `errors` are about: the first one, where it is, and how many more there are.
    private static func offer(to errors: PageDevToolsErrorSummary) -> String? {
        errors.headline.map { headline in
            [
                String(localized: "Fix “\(headline)”"), errors.sourceLine.map { "· " + $0 },
                errors.total > 1 ? "+\(errors.total - 1)" : nil,
            ].compactMap(\.self).joined(separator: " ")
        }
    }
    private var ghost: OrbitAskComposerTextView.Ghost {
        let text = draftText
        if let suggestion = suggestion ?? offeredErrors.flatMap(Self.offer) {
            return .init(text: "", words: suggestion, takesTab: true)
        }
        guard text.hasPrefix("/"), text.hasSuffix(" "), caretOffset == text.utf16.count,
            let command = commands.first(where: { text == "/\($0.name) " })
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
    /// The tab whose page goes with the next prompt: the chat's bound tab, or in the panel the tab on screen.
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
    private var attachedTabs: [TabStateModel] {
        let page = pageTabID
        return ask.attachedTabs(for: chatID).compactMap { $0 == page ? nil : model?.askTab($0) }
    }
    private var shownWebTab: TabStateModel? {
        isFullTab || !isVisible ? nil : model?.browser.shownTab.flatMap { model?.askTab($0.id) }
    }
    private var suggestionRows: [OrbitAskSuggestion] {
        if isCommandQuery { return commandRows }
        guard let mention else { return [] }
        return switch mention.kind {
        case .tabOrFile:
            tabRows(matching: mention.query).prefix(mention.query.isEmpty && !files.isEmpty ? 4 : .max) + fileRows
        case .command: agentCommandRows(matching: mention.query)
        }
    }
    private func agentCommandRows(matching query: String) -> [OrbitAskSuggestion] {
        let rows = HarnessCommand.matching(query, in: commands).map {
            OrbitAskSuggestion(
                id: "/" + $0.name, title: "/" + $0.name, detail: $0.summary, subtitle: $0.hint, symbol: "slash.circle",
                action: .write("/" + $0.name))
        }
        guard offer.commands.isEmpty, folder == nil, targetHostID == nil else { return rows }
        return rows + [
            OrbitAskSuggestion(
                id: "choose-folder", title: String(localized: "Choose a Folder…"),
                detail: String(localized: "to use its agent's commands and skills"), symbol: "folder",
                action: .chooseFolder)
        ]
    }
    private var fileRows: [OrbitAskSuggestion] {
        files.map { path in
            let parts = path.split(separator: "/")
            return OrbitAskSuggestion(
                id: "@" + path, title: String(parts.last ?? ""), detail: parts.dropLast().joined(separator: "/"),
                symbol: "doc", action: .write(path.contains(" ") ? "@\"\(path)\"" : "@" + path))
        }
    }
    private var folder: String? {
        guard let thread else { return askFolder.hostID == nil ? askFolder.path : nil }
        return thread.hostDeviceID == nil && model != nil && !isShutOut ? thread.workspacePath : nil
    }
    private var fileSearch: [String]? {
        guard let mention, mention.kind == .tabOrFile, let folder else { return nil }
        return [folder, mention.query]
    }
    private var mentionTabSearchKey: MentionTabSearchKey? {
        guard isVisible, !isShutOut, let mention, mention.kind == .tabOrFile,
            let model, let space = model.browser.shownSpace, !model.lockedSpaceIDs.contains(space.id)
        else { return nil }
        return MentionTabSearchKey(
            spaceID: space.id, revision: model.browser.sessionRevision, query: mention.query)
    }
    private var attachableTabs: [TabStateModel] {
        guard isVisible, let model, !isShutOut else { return [] }
        let page = pageTabID
        return (model.browser.shownSpace?.tabs.models ?? [])
            .filter { $0.id != page && $0.placement.isPersons && model.askTab($0.id) != nil }
            .sorted { $0.lastActivatedAt > $1.lastActivatedAt }
    }
    private func tabRows(matching query: String) -> [OrbitAskSuggestion] {
        guard !isShutOut, let model, let space = model.browser.shownSpace,
            !model.lockedSpaceIDs.contains(space.id), let key = mentionTabSearchKey
        else { return [] }
        let items: [OrbitPaletteNavigationItem]
        if mentionTabResultKey == key {
            items = mentionTabItems
        } else if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            items = model.browser.askTabs(matching: "", lockedSpaceIDs: model.lockedSpaceIDs)
        } else {
            return []
        }
        guard !items.isEmpty else { return [] }
        let attached = Set(ask.attachedTabs(for: chatID) + [pageTabID].compactMap(\.self))
        return items.tabs(notAttached: attached).map { id, item in
            OrbitAskSuggestion(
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
        let hostNotice =
            targetHostID.flatMap { ask.silence(of: $0) }
            ?? (resolvedBlocker == nil ? resolvedSendBlocker : nil)

        VStack(spacing: 6) {
            if let blocker = resolvedBlocker {
                HStack(spacing: 8) {
                    Text(verbatim: blocker.guidance ?? blocker.title).font(.subheadline).foregroundStyle(.secondary)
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
            if let hostNotice {
                Text(verbatim: hostNotice).font(.subheadline).foregroundStyle(.secondary)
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
                    composerID: AnyHashable(
                        ComposerIdentity(chatID: chatID, draftRevision: thread == nil ? (drafts?.revision ?? 0) : 0)),
                    text: draftBinding, caret: $caret, ghost: ghost, fontSize: Self.composerFontSize,
                    focusRequest: focusRequest + localFocusRequest, isFocused: $isComposerFocused,
                    isVisible: isVisible,
                    minHeight: Self.minimumComposerTextHeight,
                    onSubmit: { isAlternate in
                        if let open = contextChips.first(where: { $0.id == selectedChipID })?.open { return open() }
                        if thread?.isRunning == true, hasNothingToSend { return }
                        var row = showsSuggestions || isCommandQuery ? highlightedRow(in: suggestionRows) : nil
                        if case .write(trimmedPrompt) = row?.action { row = nil }
                        let steer =
                            thread?.isRunning == true && followUpBehavior.resolved(alternate: isAlternate).steers
                        submitOrStop(activeRow: row, steer: steer)
                    },
                    onSendQueued: {
                        guard let active = thread, ask.sendBlocker(in: active) == nil,
                            let first = ask.visibleQueuedFollowUps(in: active.id).first
                        else { return false }
                        return ask.sendQueuedFollowUp(first.id, in: active.id)
                    },
                    onEscape: handleEscape, onKey: handleKey,
                    onPaste: pasteAttachmentIfAvailable
                )
                .frame(minWidth: 0, maxWidth: .infinity)
                HStack(spacing: 8) {
                    addContextMenu
                    if host?.isLocal != false {
                        OrbitAskPermissionMenu(
                            ask: ask, chatID: thread?.id, folder: askFolder, onClose: restoreComposerFocus)
                    }
                    Spacer(minLength: 4)
                    modelControls
                    if OhmVoiceDictationController.isAvailable, !isShutOut { micButton }
                    submitButton(activeRow: commandRow, sendEnabled: sendEnabled)
                }
            }
            .padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 8)
            .frame(minWidth: 0, maxWidth: readingWidth)
            .background {
                Color.clear.orbitFloatingSurface(in: cardShape, prominence: .pill)
            }
            .overlay {
                if isDropTargeted {
                    cardShape.strokeBorder(Color.accentColor, lineWidth: 2).allowsHitTesting(false)
                }
            }
            .onDrop(of: [.fileURL, .image], isTargeted: $isDropTargeted, perform: handleDrop)
            .onGeometryChange(for: CGFloat.self) {
                $0.size.height
            } action: {
                if abs(composerCardHeight - $0) > 0.5 { composerCardHeight = $0 }
            }
            .overlay(alignment: presentsCommandListBelow ? .top : .bottom) {
                if showsSuggestions, !rows.isEmpty, composerCardHeight > 0 {
                    let dropdownShape = RoundedRectangle(cornerRadius: 16, style: .continuous)
                    OrbitAskSuggestionList(rows: rows, selectedID: $selectedRowID, onSelect: executeRow)
                        .frame(maxWidth: readingWidth).clipShape(dropdownShape)
                        .background { Color.clear.orbitFloatingSurface(in: dropdownShape, prominence: .popover) }
                        .offset(y: presentsCommandListBelow ? (composerCardHeight + 6) : -(composerCardHeight + 6))
                        .transition(.opacity)
                }
            }
            .zIndex(1)
        }
        .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 10)
        .frame(minWidth: 0, maxWidth: .infinity)
        .background {
            Button("Stop") {
                if let thread, let turn = thread.runningTurn { ask.stop(thread.id, turn: turn.id) }
            }
            .keyboardShortcut(".", modifiers: .command)
            .disabled(!(isFullTab || isVisible) || thread?.runningTurn == nil)
            .opacity(0)
            .accessibilityHidden(true)
        }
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
            mentionTabItems = []
            mentionTabResultKey = nil
            ask.cancelScheduledPrewarm(clearDraftReservation: true)
        }
        .onChange(of: isShutOut) {
            if isShutOut {
                mentionTabItems = []
                mentionTabResultKey = nil
                if isDictatingHere { dictation.cancel() }
                ask.cancelScheduledPrewarm(clearDraftReservation: true)
            }
        }
        .onChange(of: chatID) { _, _ in
            selectedRowID = nil
            selectedChipID = nil
            contextChipRowHeight = 0
            if isDictatingHere { dictation.cancel() }
            if isVisible, thread?.hostDeviceID == nil { scheduleComposerPrewarm() }
        }
        .onChange(of: [folder, resolvedModelSelection.providerID, "\(ask.permissions)"]) { _, _ in
            if isComposerFocused { scheduleComposerPrewarm() }
        }
        .onDisappear {
            if isDictatingHere { dictation.cancel() }
            ask.cancelScheduledPrewarm()
        }
        .task(id: localFolderPath) {
            guard let path = localFolderPath, !path.isEmpty else {
                cachedFolderProbe = FolderProbe(path: localFolderPath, exists: localFolderPath == nil, isGitRepo: false)
                return
            }
            let probe = await Task.detached(priority: .utility) { Self.probeFolder(at: path) }.value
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
        .task(id: mentionTabSearchKey) {
            guard let key = mentionTabSearchKey, let model,
                let snapshot = model.browser.askTabMentionSnapshot(lockedSpaceIDs: model.lockedSpaceIDs)
            else {
                mentionTabItems = []
                mentionTabResultKey = nil
                return
            }
            let matched: [AskTabMentionSnapshot.Entry]
            if key.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                matched = snapshot.entries
            } else {
                matched = await Task.detached(priority: .userInitiated) {
                    snapshot.matching(key.query)
                }.value
            }
            guard !Task.isCancelled, !isShutOut, let liveModel = self.model,
                let space = liveModel.browser.shownSpace, space.id == key.spaceID,
                !liveModel.lockedSpaceIDs.contains(space.id),
                liveModel.browser.sessionRevision == key.revision,
                mentionTabSearchKey == key
            else { return }
            let favicons = liveModel.browser.core.state.favicons
            mentionTabItems = matched.map { entry in
                OrbitPaletteNavigationItem(
                    id: entry.id.uuidString, title: entry.title, subtitle: entry.subtitle, symbol: "globe",
                    faviconData: favicons.icon(of: entry.id)?.data, kind: .tab, action: .switchToTab(entry.id))
            }
            mentionTabResultKey = key
        }
        .task(id: errorWatch) {
            devErrors = nil
            guard let page = devPage else { return }
            while !Task.isCancelled {
                let errors = page.devErrorSummary()
                if devErrors != errors { devErrors = errors }
                try? await Task.sleep(for: .seconds(2))
            }
        }
        .task(id: isFullTab || isVisible ? targetHostID : nil) {
            if let targetHostID { await ask.keepRemoteProvidersFresh(for: targetHostID) }
        }
        .task(id: thread?.runningTurn?.id) {
            takesStop = false
            guard thread?.isRunning == true else { return }
            try? await Task.sleep(for: .milliseconds(350))
            takesStop = !Task.isCancelled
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
        (panel.prompt, panel.canChooseFiles, panel.canChooseDirectories) = (
            prompt, canChooseFiles, canChooseDirectories
        )
        (panel.allowsMultipleSelection, panel.canCreateDirectories) = (allowsMultipleSelection, canCreateDirectories)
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

    nonisolated private static func makeTempAttachmentURL(named filename: String) -> URL? {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "Ohm Ask Attachments/\(UUID().uuidString)", directoryHint: .isDirectory)
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else {
            return nil
        }
        return folder.appending(path: filename)
    }

    nonisolated private static func writeTempAttachment(_ data: Data, named filename: String) -> URL? {
        guard let file = makeTempAttachmentURL(named: filename) else { return nil }
        guard (try? data.write(to: file)) != nil else {
            try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
            return nil
        }
        return file
    }

    nonisolated private static func writeTempImage(png: Data? = nil, tiff: Data?, named filename: String) -> URL? {
        (png ?? tiff.flatMap { NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) })
            .flatMap { writeTempAttachment($0, named: filename) }
    }

    private var addContextMenu: some View {
        let isLocal = thread?.hostDeviceID == nil
        let attached = ask.attachedPage(for: chatID)
        return Menu {
            Group {
                Button(
                    isLocal ? "Attach Files…" : "Attach Pictures…", systemImage: isLocal ? "paperclip" : "photo",
                    action: chooseAttachments)
                Button("Capture Screen Area…", systemImage: "viewfinder", action: captureScreenArea)
                Button("Choose Folder…", systemImage: "folder") {
                    DispatchQueue.main.async { showsMenuFolderPicker = true }
                }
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
                        ) {
                            if isAttached {
                                setPageOmitted(true, tabID: pageTabID)
                            } else {
                                attachPage(of: shownWebTab)
                            }
                        }
                        if !isShutOut {
                            Button("Pick Element", systemImage: "scope") { pickElement(on: shownWebTab) }
                                .disabled(model?.askPage(shownWebTab.id)?.offersElements != true)
                        }
                    }
                    let tabs = attachableTabs
                    if !tabs.isEmpty {
                        let attachedTabs = ask.attachedTabs(for: chatID)
                        Menu("Attach Tab", systemImage: "square.on.square") {
                            ForEach(tabs, id: \.id) { tab in
                                Button(
                                    tab.displayTitle, systemImage: attachedTabs.contains(tab.id) ? "checkmark" : "globe"
                                ) {
                                    toggleTab(tab.id)
                                }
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
        .ohmPopover(isPresented: $showsMenuFolderPicker, arrowEdge: .top) {
            folderPicker { showsMenuFolderPicker = false }
        }
        .onChange(of: showsMenuFolderPicker) { wasShown, isShown in
            if wasShown, !isShown { restoreComposerFocus() }
        }
        .accessibilityLabel("Add Context").help("Attach files, folder, or current page")
    }

    private var askFolder: AskFolder {
        if let thread { return AskFolder(hostID: thread.hostDeviceID, path: thread.workspacePath) }
        return drafts?.folder(in: chatID, defaultPath: startingFolder) ?? AskFolder(path: startingFolder)
    }

    private func folderPicker(onDismiss: @escaping () -> Void) -> some View {
        OrbitAskFolderPicker(
            ask: ask, selected: askFolder, isRunning: thread?.isRunning == true, onSelect: choose,
            chatID: thread?.id, onChooseOther: { chooseOtherFolder(on: $0) },
            onEditFolder: onEditFolder, canMoveToWorktree: canMoveToWorktree,
            isMovingToWorktree: isMovingToWorktree, onMoveToWorktree: moveToWorktree, onDismiss: onDismiss)
    }

    private func chooseOtherFolder(on mac: BrowserAskHost? = nil) {
        if let mac, !mac.isLocal {
            browsedMac = mac
            return
        }
        Self.pickLocalFolder(startingAt: folder) { choose(AskFolder(path: $0)) }
    }

    private func choose(_ chosen: AskFolder) {
        guard chosen.hostID == nil, let path = chosen.path else {
            if let thread {
                ask.setFolder(chosen, for: thread.id)
            } else {
                drafts?.setFolder(chosen, in: chatID, ask: ask)
            }
            return
        }
        let origin = originCheck()
        Task {
            guard let approved = await OhmWorkspaceService().approveUserSelectedFolder(path) else {
                BrowserNoticeCenter.shared.post(
                    .failure(String(localized: "Agents can’t work in “\(chosen.name)”. Choose a folder inside it.")))
                return
            }
            guard origin.isCurrent() else { return }
            let approvedFolder = AskFolder(path: approved)
            if let activeID = origin.id, ask.thread(activeID) != nil {
                ask.setFolder(approvedFolder, for: activeID)
            } else {
                drafts?.setFolder(approvedFolder, in: origin.id, ask: ask)
            }
        }
    }

    private var startingFolder: String? {
        guard let model, !isShutOut else { return nil }
        return ask.startingFolder(in: model.browser.shownSpace?.id)
    }

    private var contextChips: [ContextChip] {
        let (id, folder) = (chatID, askFolder)
        let mac = ask.hosts.count > 1 ? host : nil
        let removePage = { setPageOmitted(true, tabID: pageTabID) }
        var chips: [ContextChip] = []
        if let path = folder.path {
            let isThere = folder.hostID != nil || cachedFolderProbe.path != path || cachedFolderProbe.exists
            chips.append(
                ContextChip(
                    id: "folder",
                    title: isThere ? ask.name(of: folder) : String(localized: "\(ask.name(of: folder)) (Missing)"),
                    site: mac?.name ?? "",
                    icon: isThere ? .folder(ask.entry(of: folder)) : .symbol("folder.badge.questionmark"),
                    truncation: .tail,
                    remove: {
                        let cleared = AskFolder(hostID: folder.hostID)
                        if let thread {
                            ask.setFolder(cleared, for: thread.id)
                        } else {
                            drafts?.setFolder(cleared, in: id, ask: ask)
                        }
                    }))
        } else if let mac {
            chips.append(ContextChip(id: "folder", title: mac.name, icon: .symbol(mac.symbol)))
        }
        if let pageTab {
            chips.append(ContextChip(page: pageTab, title: pageTab.displayTitle, remove: removePage))
        } else if let page = ask.attachedPage(for: id) {
            if let quote = page.selection {
                chips.append(
                    ContextChip(
                        id: "passage", title: quote.split(whereSeparator: \.isWhitespace).joined(separator: " "),
                        icon: .symbol("text.quote"), truncation: .tail, remove: { ask.setAttachedPage(nil, for: id) }))
            } else if let tab = page.tabID.flatMap({ model?.askTab($0) }) {
                chips.append(ContextChip(page: tab, title: page.displayTitle, remove: removePage))
            } else {
                chips.append(
                    ContextChip(
                        id: "page", title: page.displayTitle, icon: .symbol("doc.text"), truncation: .tail,
                        remove: removePage))
            }
        }
        chips += attachedTabs.map { tab in ContextChip(page: tab, title: tab.displayTitle) { toggleTab(tab.id) } }
        chips += quotes.map { quote in
            ContextChip(
                id: quote.id.uuidString, title: quote.label, icon: .symbol("text.quote"), truncation: .tail,
                quote: quote, open: { quoting.go(to: quote) },
                remove: { ask.setQuotes(quotes.filter { $0.id != quote.id }, for: id) })
        }
        chips += elements.map { element in
            ContextChip(
                id: element.id.uuidString, title: element.title,
                icon: .symbol("chevron.left.forwardslash.chevron.right"), help: element.place,
                open: { show(element) }, copy: { copyForAgent(element) },
                remove: { ask.detachElement(element.id, for: id) })
        }
        if let errors = pageErrors {
            chips.append(
                ContextChip(
                    id: "errors", title: errors.headline, site: errors.count > 1 ? "+\(errors.count - 1)" : "",
                    icon: .symbol("exclamationmark.triangle"), truncation: .tail,
                    help: errors.details.joined(separator: "\n"), remove: { ask.setPageErrors(nil, for: id) }))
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
            let flow = ContextChipFlowLayout(spacing: 6, lineSpacing: 6) {
                ForEach(chips) { chipView($0) }
            }
            .onGeometryChange(for: CGFloat.self) {
                $0.size.height
            } action: {
                if abs(contextChipRowHeight - $0) > 0.5 { contextChipRowHeight = $0 }
            }
            if chips.count > 1, contextChipRowHeight > Self.maxContextChipRowHeight + 0.5 {
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        flow
                    }
                    .frame(height: Self.maxContextChipRowHeight)
                    .onChange(of: selectedChipID) { _, id in if let id { proxy.scrollTo(id) } }
                }
            } else {
                flow
            }
        }
    }

    private func chipView(_ chip: ContextChip) -> some View {
        let isSelected = chip.id == selectedChipID
        let content = HStack(spacing: 4) {
            switch chip.icon {
            case .symbol(let name): Image(systemName: name).fixedSize()
            case .folder(let entry): OrbitAskFolderIcon(entry: entry, size: 13).fixedSize()
            case .tab(let tab):
                if let favicons = model?.browser.core.state.favicons {
                    OrbitTabFaviconView(tab: tab, favicons: favicons, size: 14, cornerRadius: 3).fixedSize()
                }
            }
            Text(verbatim: chip.displayTitle).truncationMode(chip.truncation).accessibilityLabel(
                Text(verbatim: chip.title)
            )
            .foregroundStyle(chip.site.isEmpty && !isSelected ? .secondary : .primary)
            if !chip.site.isEmpty {
                Text(verbatim: chip.site).truncationMode(.tail).layoutPriority(0.5)
            }
        }
        .lineLimit(1).fixedSize(horizontal: false, vertical: true)
        .contentShape(.rect).accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .layoutPriority(0)
        return HStack(spacing: 4) {
            if chip.id == "folder" {
                Button {
                    showsFolderPicker.toggle()
                } label: {
                    content
                }
                .buttonStyle(.plain)
                .ohmPopover(isPresented: $showsFolderPicker, arrowEdge: .top) {
                    folderPicker { showsFolderPicker = false }
                }
                .onChange(of: showsFolderPicker) { wasShown, isShown in
                    if wasShown, !isShown { restoreComposerFocus() }
                }
                .layoutPriority(0)
            } else if let open = chip.open {
                Button(action: open) { content }.buttonStyle(.plain).layoutPriority(0)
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
                .fixedSize().layoutPriority(1)
                .ohmPopover(isPresented: quoting.isCommenting(on: quote.id), arrowEdge: .top) {
                    OrbitAskQuoteCommentView(quoting: quoting)
                }
            }
            if let remove = chip.remove {
                Button(action: remove) { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).accessibilityLabel("Remove \(chip.title)")
                    .fixedSize().layoutPriority(1)
            }
        }
        .font(.subheadline)
        .foregroundStyle(isSelected ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
        .padding(.horizontal, 8).frame(height: 22)
        .background(isSelected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.fill.tertiary), in: Capsule())
        .help(chip.fullTitle)
        .contextMenu {
            if chip.id == "folder", let path = askFolder.path {
                Group {
                    if askFolder.hostID == nil {
                        OrbitAskOpenFolderMenu(path: path)
                    }
                    if canMoveToWorktree {
                        Button("Move to Worktree", systemImage: "arrow.triangle.branch", action: moveToWorktree)
                            .disabled(isMovingToWorktree)
                    }
                    Button("Folder Settings…", systemImage: "gearshape") { onEditFolder(askFolder) }
                }
                .labelStyle(.titleAndIcon)
                if chip.remove != nil { Divider() }
            }
            if let copy = chip.copy {
                Button("Copy for Agent", systemImage: "doc.on.doc", action: copy).labelStyle(.titleAndIcon)
            }
            if let remove = chip.remove {
                Button("Remove", systemImage: "xmark.circle", action: remove).labelStyle(.titleAndIcon)
            }
        }
        .layoutValue(key: ChipMaxWidthKey.self, value: chip.maximumWidth + 36)
        .id(chip.id)
    }

    private func setPageOmitted(_ omits: Bool, tabID: UUID?) {
        ask.setAttachedPage(nil, for: chatID)
        ask.setOmitsPage(
            omits, tabID: tabID, address: tabID.flatMap { model?.askPageContext($0)?.address }, for: chatID)
    }

    private func attachPage(of tab: TabStateModel) {
        setPageOmitted(false, tabID: tab.id)
        if pageTab?.id != tab.id { ask.setAttachedPage(model?.askPageContext(tab.id), for: chatID) }
    }

    /// Lets the person point at elements of `tab`'s page, which stays beside the chat.
    private func pickElement(on tab: TabStateModel) {
        guard let page = model?.askPage(tab.id) else { return }
        page.pickElements { element in
            ask.attach(element, for: composerID())
            if !page.isPickingElement { isComposerFocused = true }
        } onTakeBack: {
            ask.detachElement($0, for: composerID())
        }
    }

    private func copyForAgent(_ element: BrowserAskElement) {
        guard let core = model?.browser.core else { return }
        OrbitAskMarkdownView.copyString(element.copied(through: core))
        model?.chrome.showNotice(.copied)
    }

    /// Outlines `element` on its page, while the page still shows it.
    private func show(_ element: BrowserAskElement) {
        guard let selector = element.inspection.selector else { return }
        element.tabID.flatMap { model?.askPage($0) }?.highlightElement(selector)
    }

    private func toggleTab(_ id: UUID) {
        let tabs = ask.attachedTabs(for: chatID)
        ask.setAttachedTabs(tabs.contains(id) ? tabs.filter { $0 != id } : tabs + [id], for: chatID)
    }

    private func attach(_ urls: [URL], to threadID: UUID?) {
        let current = ask.attachments(for: threadID)
        let known = Set(current.map(\.path))
        let all = current + urls.filter { !known.contains($0.path) }.map { BrowserAskAttachment(fileURL: $0) }
        if let refusal = refusal(of: all) {
            BrowserNoticeCenter.shared.post(.failure(refusal))
            return
        }
        ask.setAttachments(all, for: threadID)
    }

    /// Why `files` can't go along to the Mac this chat runs on, or nil when they can.
    private func refusal(of files: [BrowserAskAttachment]) -> String? {
        guard let mac = host, !mac.isLocal else { return nil }
        if !files.allSatisfy(\.isPicture) {
            return String(localized: "Only pictures can go along to \(mac.name).")
        }
        guard files.count > RemoteChatAttachment.maxCount else { return nil }
        return String(localized: "Up to \(RemoteChatAttachment.maxCount) pictures can go along to \(mac.name).")
    }

    private func chooseAttachments() {
        let origin = originCheck()
        Self.presentPanel(
            prompt: String(localized: "Attach"), canChooseFiles: true, canChooseDirectories: false,
            allowsMultipleSelection: true
        ) { if origin.isCurrent() { attach($0, to: origin.id) } }
    }

    private func captureScreenArea() {
        guard BrowserSystemPermissionMonitor.shared.isAllowed(.screenRecording) else {
            BrowserPermissionGuide.shared.show(.screenRecording)
            return
        }
        guard let file = Self.makeTempAttachmentURL(named: "Screen Capture.png") else {
            BrowserNoticeCenter.shared.post(.failure(String(localized: "Couldn’t prepare screen capture.")))
            return
        }
        let finish = beginImport(isTemporary: true)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = ["-i", "-r", file.path]
        process.terminationHandler = { completed in
            let didCapture = completed.terminationStatus == 0 && FileManager.default.fileExists(atPath: file.path)
            if !didCapture { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
            finish(didCapture ? file : nil)
        }
        do { try process.run() } catch {
            try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
            finish(nil)
            BrowserNoticeCenter.shared.post(.failure(String(localized: "Couldn’t start screen capture.")))
        }
    }

    private func beginImport(isTemporary: Bool) -> @Sendable (URL?) -> Void {
        pendingImportCount += 1
        let origin = originCheck(matchLastTurn: true)
        let finish: @MainActor (URL?) -> Void = { url in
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
        return { url in Task { @MainActor in finish(url) } }
    }

    private func importDetached(make: @escaping @Sendable () -> URL?) {
        let finish = beginImport(isTemporary: true)
        Task.detached(priority: .userInitiated) { finish(make()) }
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        var handled = false
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                handled = true
                let finish = beginImport(isTemporary: false)
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    finish((item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) } ?? (item as? URL))
                }
            } else if provider.canLoadObject(ofClass: NSImage.self) {
                handled = true
                let finish = beginImport(isTemporary: true)
                provider.loadObject(ofClass: NSImage.self) { object, _ in
                    finish(
                        Self.writeTempImage(tiff: (object as? NSImage)?.tiffRepresentation, named: "Dropped Image.png"))
                }
            }
        }
        return handled
    }

    /// Intercepts Finder files, clipboard images and long text as attachments; returns `false` for normal paste.
    private func pasteAttachmentIfAvailable() -> Bool {
        let board = NSPasteboard.general
        if board.availableType(from: [.fileURL]) != nil,
            let files = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
            !files.isEmpty
        {
            attach(files, to: chatID)
            return true
        }
        if board.availableType(from: [.string]) != nil, let text = board.string(forType: .string) {
            guard thread?.hostDeviceID == nil else { return false }
            guard text.count > Self.longPaste.characters || text.split(separator: "\n").count > Self.longPaste.lines
            else { return false }
            let filename = String(localized: "Pasted Text") + ".txt"
            importDetached { Self.writeTempAttachment(Data(text.utf8), named: filename) }
            return true
        }
        let pngData = board.data(forType: .png)
        let tiffData =
            pngData == nil
            ? (board.data(forType: .tiff) ?? NSImage(pasteboard: board)?.tiffRepresentation)
            : nil
        guard pngData != nil || tiffData != nil else { return false }
        importDetached { Self.writeTempImage(png: pngData, tiff: tiffData, named: "Pasted Image.png") }
        return true
    }

    // MARK: - Actions - Commands & Keyboard

    private func highlightedRow(in rows: [OrbitAskSuggestion]) -> OrbitAskSuggestion? {
        OrbitAskSuggestion.resolvedSelectedID(selectedRowID, in: rows).flatMap { id in rows.first { $0.id == id } }
    }

    private func handleKey(_ key: OrbitAskComposerTextView.Key) -> Bool {
        switch key {
        case .up, .down: return moveSuggestion(by: key == .up ? -1 : 1) || recallPrompt(older: key == .up)
        case .left: return caretOffset == 0 && selectChip(by: -1)
        case .right: return selectedChipID != nil ? selectChip(by: 1) : takeSuggestion()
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
        if let suggestion {
            replaceDraft(suggestion)
            return true
        }
        guard let errors = offeredErrors, let words = Self.offer(to: errors), let tab = shownWebTab, let page = devPage
        else { return false }
        ask.setPageErrors(
            BrowserAskPageErrors(errors, tabID: tab.id, spaceID: page.spaceID, link: page.linkToCopy), for: chatID)
        replaceDraft(words)
        return true
    }

    private func moveSuggestion(by delta: Int) -> Bool {
        guard showsSuggestions, !suggestionRows.isEmpty else { return false }
        selectedRowID = OrbitAskSuggestion.moveSelection(selectedRowID, by: delta, in: suggestionRows)
        return true
    }

    private func selectChip(by step: Int) -> Bool {
        let chips = contextChips
        guard !chips.isEmpty else { return false }
        let next = max(0, (chips.firstIndex { $0.id == selectedChipID } ?? chips.count) + step)
        selectedChipID = chips.indices.contains(next) ? chips[next].id : nil
        return true
    }

    private func handleEscape() -> Bool {
        if let page = shownWebTab.flatMap({ model?.askPage($0.id) }), page.isPickingElement {
            page.cancelElementPicking()
        } else if selectedChipID != nil {
            selectedChipID = nil
        } else if showsSuggestions, !suggestionRows.isEmpty {
            suggestionsDismissed = true
            selectedRowID = nil
        } else if let thread, suggestion != nil {
            ask.dismissSuggestion(for: thread.id)
        } else if offeredErrors != nil {
            devPage?.dismissDevErrors()
            devErrors = nil
        } else if let thread, let turn = thread.runningTurn {
            ask.stop(thread.id, turn: turn.id)
        } else if !isFullTab, let onCloseDrawer {
            onCloseDrawer()
        } else {
            isComposerFocused = false
        }
        return true
    }

    private var earlierPrompts: [String] {
        var turns = thread?.turns ?? []
        if turns.isEmpty, let spaceID = model?.browser.shownSpace?.id {
            turns = ask.chats(in: spaceID).flatMap(\.turns).sorted { $0.startedAt < $1.startedAt }
        }
        var seen = Set<String>()
        return turns.reversed().map(\.displayPrompt).filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    private func recallPrompt(older: Bool) -> Bool {
        let prompts = earlierPrompts
        let shown = recalledPrompt.flatMap { prompts.indices.contains($0) && prompts[$0] == draftText ? $0 : nil }
        guard shown == nil ? draftText.isEmpty && older : caret == 0 || caret == draftText.utf16.count else {
            return false
        }
        let next = (shown ?? -1) + (older ? 1 : -1)
        guard next < prompts.count else { return shown != nil }
        recalledPrompt = next < 0 ? nil : next
        replaceDraft(next < 0 ? "" : prompts[next])
        return true
    }

    private func executeRow(_ row: OrbitAskSuggestion) {
        selectedRowID = nil
        switch row.action {
        case .command(let command):
            ask.setDraft("", for: chatID)
            command.action()
        case .attachTab(let id):
            guard let mention, !isShutOut, model?.askTab(id) != nil else { return }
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
        let currentSelection =
            thread.map(ask.selection)
            ?? drafts?.selection(in: chatID, fallbackFolder: askFolder, ask: ask)
            ?? ask.defaultSelection(for: askFolder)
        let effortID = currentSelection.effortID ?? selection.model?.defaultEffortID
        let actual =
            selection.model?.id == "default"
            ? selection.provider?.models.first { $0.id == thread?.turns.last?.modelTitle } : nil
        let resolved = selection.provider.map { provider in
            AskModelLabel(
                providerID: provider.id, symbol: provider.symbol,
                title: actual?.title ?? selection.model?.title ?? provider.title)
        }
        // Until the agents are found, what the field said last for this choice stands in, or nothing.
        let shown =
            resolved ?? ask.modelLabel(of: thread, in: askFolder)
            ?? (ask.hasFoundProviders
                ? AskModelLabel(providerID: selection.providerID, symbol: selection.symbol, title: "Model") : nil)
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
        } else if let shown {
            Button {
                showsModels.toggle()
            } label: {
                HStack(spacing: 4) {
                    OrbitProviderIcon(providerID: shown.providerID, fallbackSymbol: shown.symbol)
                    choiceLabel(shown.title)
                }
            }
            .buttonStyle(.plain)
            .ohmPopover(isPresented: $showsModels, arrowEdge: .top) {
                OrbitAskModelPicker(
                    providers: providers, selectedProviderID: selection.provider?.id,
                    selectedModelID: selection.model?.id,
                    onSelect: { provider, model in
                        choose(
                            model, of: provider, effortID: ask.effort(for: model, of: provider.id, on: targetHostID))
                    },
                    onOpenSettings: targetHostID == nil
                        ? onOpenSettings.map { open in
                            { providerID in
                                if let providerID { OrbitSettingsWindowController.shared.focusProvider(providerID) }
                                open(.ask)
                            }
                        } : nil)
            }
            .help(thread?.isRunning == true ? "Change model for your next message" : "Change model")
            .accessibilityLabel(Text("Model: \(shown.title)"))
            .accessibilityIdentifier("orbit-ask-model-picker")
            .onChange(of: showsModels) { wasShown, isShown in
                if wasShown, !isShown { restoreComposerFocus() }
            }
            .onChange(of: resolved, initial: true) { _, resolved in remember(resolved) }
            .onChange(of: chatID) { remember(resolved) }
            if let provider = selection.provider, let model = selection.model, let activeEffort {
                Button {
                    showsEffort.toggle()
                } label: {
                    choiceLabel(activeEffort.title)
                }
                .buttonStyle(.plain).fixedSize()
                .ohmPopover(isPresented: $showsEffort, arrowEdge: .top) {
                    OrbitAskEffortPicker(
                        efforts: model.efforts, selectedEffortID: activeEffort.id,
                        onSelect: { choose(model, of: provider, effortID: $0.id) })
                }
                .help("Change effort").accessibilityLabel(Text("Effort: \(activeEffort.title)"))
                .accessibilityIdentifier("orbit-ask-effort-picker")
                .onChange(of: showsEffort) { wasShown, isShown in
                    if wasShown, !isShown { restoreComposerFocus() }
                }
            }
        }
    }

    private func remember(_ label: AskModelLabel?) {
        if let label { ask.rememberModelLabel(label, of: thread, in: askFolder) }
    }

    private func restoreComposerFocus() {
        DispatchQueue.main.async { localFocusRequest += 1 }
    }

    private func choiceLabel(_ title: String) -> some View {
        HStack(spacing: 4) {
            Text(verbatim: title).lineLimit(1)
            Image(systemName: "chevron.down").imageScale(.small)
        }
        .foregroundStyle(.primary).contentShape(.rect)
    }

    private func choose(_ model: BrowserAskModel, of provider: BrowserAskProvider, effortID: String?) {
        guard !isShutOut else { return }
        if let thread {
            ask.setModel(providerID: provider.id, modelID: model.id, effortID: effortID, for: thread.id)
        } else {
            drafts?.setModel(providerID: provider.id, modelID: model.id, effortID: effortID, in: chatID, ask: ask)
        }
    }

    private var micButton: some View {
        let isActive = isDictatingHere
        let symbol = isActive ? "mic.fill" : "mic"
        let title = isActive ? String(localized: "Stop Dictating") : String(localized: "Dictate")
        let help = isActive ? String(localized: "Stop dictating") : String(localized: "Dictate prompt")
        return Button(action: toggleDictation) {
            Image(systemName: symbol)
                .contentTransition(.symbolEffect(.replace))
                .foregroundStyle(isActive ? OhmStatusTone.danger.color : Color.secondary)
        }
        .buttonStyle(BrowserFieldButtonStyle(symbolSize: 13, size: CGSize(width: 28, height: 28)))
        .disabled(dictation.phase.isLive && !isActive)
        .accessibilityLabel(title)
        .accessibilityIdentifier("orbit-ask-mic-button")
        .help(help)
    }

    private func toggleDictation() {
        let origin = originCheck()
        let baseDraft = draftText
        var written = baseDraft
        isComposerFocused = true
        dictation.toggleComposerDictation { spoken in
            // Words sent or changed meanwhile are the person's, and end the dictation.
            guard origin.isCurrent(), !isShutOut, draftText == written else { return dictation.cancel() }
            written = OhmVoiceDictationController.mergingDictation(spoken, onto: baseDraft)
            replaceDraft(written)
        }
    }

    /// One button throughout, so it turns from quiet to Send and from Send to Stop in place.
    private func submitButton(activeRow: OrbitAskSuggestion?, sendEnabled: Bool) -> some View {
        let isRunning = thread?.isRunning == true
        let isStop = isRunning && hasNothingToSend
        let isFollowUp = isRunning && !isCommandQuery && !isStop && sideQuestion == nil && fork == nil
        let behavior = followUpBehavior
        let symbol =
            isStop ? "stop.fill" : isFollowUp ? behavior.symbol : activeRow == nil ? "arrow.up" : "return"
        let title =
            isStop
            ? String(localized: "Stop")
            : isFollowUp
                ? behavior.actionTitle : activeRow == nil ? String(localized: "Send") : String(localized: "Run")
        let help =
            isStop
            ? String(localized: "Stop (Esc)")
            : isFollowUp
                ? "\(behavior.actionTitle) (Return) · \(behavior.alternate.actionTitle) (⌘Return)"
                : String(localized: "Send (Return)")
        let motion = OhmMotion.resolved(OhmMotion.micro, reduceMotion: reduceMotion)
        return Button {
            submitOrStop(activeRow: activeRow, steer: isFollowUp && behavior.steers)
        } label: {
            Image(systemName: symbol).contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(SubmitButtonStyle(isReady: isStop || sendEnabled))
        .disabled(isStop ? !takesStop : !sendEnabled)
        .animation(motion, value: symbol).animation(motion, value: isStop || sendEnabled)
        .accessibilityLabel(title).help(help)
    }

    private var canSubmitAsk: Bool {
        !isCommandQuery && !hasNothingToSend && pendingImportCount == 0 && resolvedSendBlocker == nil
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
        guard let model, !isShutOut, host?.isLocal != false, isFullTab || isVisible else {
            return ask.cancelScheduledPrewarm(clearDraftReservation: isShutOut)
        }
        ask.schedulePrewarm(
            threadID: thread?.id, spaceID: thread?.spaceID ?? model.browser.shownSpace?.id,
            isPrivateSpace: false, isSpaceLocked: false)
    }

    private var canMoveToWorktree: Bool {
        askFolder.hostID == nil
            && askFolder.path.map {
                thread?.isRunning != true && cachedFolderProbe.path == $0 && cachedFolderProbe.isGitRepo
            } == true
    }

    nonisolated private static func probeFolder(at path: String) -> FolderProbe {
        var isDirectory: ObjCBool = false
        let exists =
            path.hasPrefix("/") && FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
            && isDirectory.boolValue
        return FolderProbe(path: path, exists: exists, isGitRepo: exists && isGitRepository(at: path))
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
        let (origin, title) = (originCheck(), thread?.title)
        isMovingToWorktree = true
        Task {
            defer { isMovingToWorktree = false }
            do {
                let created = try await AgentWorktreeManager.createWorktree(
                    repoPath: repoPath, taskID: UUID(), title: title)
                let setup = await OhmHooksEngine().runWorktreeSetupScript(in: created.path, repoRoot: repoPath)
                let approved = await OhmWorkspaceService().approveUserSelectedFolder(created.path) ?? created.path
                let targetID =
                    origin.id.flatMap { ask.thread($0) != nil ? $0 : nil }
                    ?? (origin.isCurrent() ? ensureActiveThread().id : nil)
                if let targetID { ask.setFolder(AskFolder(path: approved), for: targetID) }
                let message =
                    setup.succeeded
                    ? String(localized: "Moved to worktree \(created.branch)")
                    : String(localized: "Moved to worktree \(created.branch) (setup exited \(setup.exitCode))")
                BrowserNoticeCenter.shared.post(BrowserNotice(message: message, systemImage: "arrow.triangle.branch"))
            } catch { BrowserNoticeCenter.shared.post(.failure(error.localizedDescription)) }
        }
    }

    private func submitAsk(steer: Bool = false) {
        quoting.save()
        guard canSubmitAsk else { return }
        let (sideQuestion, fork) = (sideQuestion, fork)
        // The command alone shows what to write after it.
        if sideQuestion?.words.isEmpty == true { return replaceDraft("/\(AskSideQuestion.command.name) ") }
        let (pendingID, typedPrompt, quotes, pageTab, pageErrors) = (
            chatID, trimmedPrompt, quotes, pageTab, pageErrors
        )
        let files = attachments + elements.compactMap(\.picture)
        if let refusal = refusal(of: files) {
            BrowserNoticeCenter.shared.post(.failure(refusal))
            return
        }
        let elements = elements.map { element in
            var sent = element
            sent.picture = nil
            return sent
        }
        let tabs = attachedTabs.compactMap { model?.askAttachedTab($0.id) }
        let active = ensureActiveThread()
        let prompt =
            !typedPrompt.isEmpty || !quotes.isEmpty
            ? typedPrompt
            : !elements.isEmpty
                ? String(localized: "Explain what I picked.")
                : pageErrors.map { String(localized: "Fix “\($0.headline)”") }
                    ?? String(localized: "What’s in the attached files?")
        let isOwnTab = !active.turns.isEmpty && pageTab?.id == active.boundTabID && active.hostDeviceID == nil
        var page = ask.attachedPage(for: active.id)
        if page == nil, !isOwnTab || !tabs.isEmpty || sideQuestion != nil || fork?.words.isEmpty == false {
            page = pageTab.flatMap { model?.askPageContext($0.id) }
        }
        if !tabs.isEmpty {
            page = page ?? BrowserAskPageContext(link: nil, title: "")
            page?.sources = tabs
        }
        if !quotes.isEmpty {
            page = page ?? BrowserAskPageContext(link: nil, title: "")
            page?.quotes = quotes
        }
        if !elements.isEmpty {
            page = page ?? BrowserAskPageContext(link: nil, title: "")
            page?.elements = elements
        }
        if let pageErrors {
            page = page ?? BrowserAskPageContext(link: nil, title: "")
            page?.errors = pageErrors
        }
        let boundTabID = isFullTab || active.isRunning || page?.selection != nil ? nil : page?.tabID
        let isSent =
            if let sideQuestion {
                ask.startSideChat(sideQuestion.words, beside: active.id, page: page, attachments: files) != nil
            } else if let fork {
                ask.forkChat(active.id, saying: fork.words, page: page, attachments: files) != nil
            } else {
                ask.submit(
                    prompt: prompt, steer: steer, in: active.id, page: page, attachments: files,
                    boundTabID: boundTabID)
            }
        if isSent {
            ask.setDraft("", for: active.id)
            ask.setAttachments([], for: pendingID)
            ask.setQuotes([], for: pendingID)
            ask.setElements([], for: pendingID)
            ask.setPageErrors(nil, for: pendingID)
        } else if fork != nil {
            BrowserNoticeCenter.shared.post(.failure(String(localized: "There’s no finished reply to fork from yet.")))
        }
    }
}

extension OrbitAskComposerView.ContextChip {
    @MainActor fileprivate init(page tab: TabStateModel, title: String, remove: @escaping () -> Void) {
        let site = OrbitPaletteNavigationItem.stripWWW(tab.address?.host() ?? "")
        self.init(
            id: tab.id.uuidString, title: title, site: site == title ? "" : site, icon: .tab(tab), truncation: .tail,
            remove: remove)
    }
}

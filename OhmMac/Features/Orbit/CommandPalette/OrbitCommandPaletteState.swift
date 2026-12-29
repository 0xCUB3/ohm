import AppKit
import Darwin
import Observation
import SwiftUI

// MARK: - Types

struct OrbitPaletteSectionModel: Identifiable {
    let id: String
    let title: String?
    let rows: [OrbitPaletteRowModel]
}

struct OrbitPaletteRowModel: Identifiable {
    enum Action {
        case navigation(OrbitPaletteNavigationAction)
        case command(OrbitPaletteBrowserCommand)
        case ask
        case openChat(UUID)
        case restoreClosed(tabID: UUID, spaceID: UUID, fallbackURL: String?)
    }

    let id: String
    let title: String
    var subtitle: String? = nil
    let symbol: String
    var faviconData: Data? = nil
    var shortcut: String? = nil
    var isChecked = false
    let action: Action
}

struct OrbitPaletteSectionCacheKey: Equatable {
    let query: String
    let mode: OrbitCommandBarMode
    let forDisplay: Bool
    let floating: Bool
    let sessionRevision: BrowserSessionRevision
    let spaceID: UUID?
    let isPrivate: Bool
    let isLocked: Bool
    let lockedSpaceIDs: Set<UUID>
    let shownTabID: UUID?
    let activePageID: UUID?
    let canUseAsk: Bool
    let hasAttachedWebPage: Bool
    let allowsInlineCompletion: Bool
    let askModifiersRaw: UInt
    let selectedAskHostID: UUID?
    let askHostsFingerprint: Int
    let chatIndexRevision: Int
    let chatThreadsFingerprint: Int
    let rankedFingerprint: Int
    let completion: AddressCompletion?
    let commandContextFingerprint: Int
    let timeBucket: Int
}

struct OrbitPaletteCachedSections {
    let key: OrbitPaletteSectionCacheKey
    let sections: [OrbitPaletteSectionModel]
    let flatRows: [OrbitPaletteRowModel]
}

/// Window-scoped state for Orbit's Safari-style address bar editing and Ask switcher.
@MainActor
@Observable
final class OrbitCommandPaletteController {
    // MARK: - Variables

    let searchEngine = OrbitPaletteSearchEngine()
    var selectedID: String?
    // The toolbar and results are separate views. Both need the same reveal
    // state so Return can only activate a row that was offered to the user.
    var revealsMatches = false
    @ObservationIgnored weak var resultsPanel: NSView?
    var allowsInlineCompletion = false
    var heldModifiers: NSEvent.ModifierFlags = []
    var isPresented: Bool = false
    var mode: OrbitCommandBarMode = .search
    var opensInNewTab: Bool = false
    var query: String = ""
    /// Preserved Ask draft kept across Esc and outside-click dismissal until submitted or cleared.
    private(set) var askDraft: String = ""
    /// The page's own address the field opened with, which is never a question for Ask.
    private var openedAddress = ""
    /// Whether an Ask dispatch attaches the active web page as context.
    var attachesActivePage: Bool = true
    /// Preferred host device for Ask when a linked Mac is online; `nil` targets this Mac.
    var selectedAskHostID: UUID? = nil

    /// Incremented on every open or mode change so the native text field reclaims focus.
    private(set) var focusRevision: Int = 0
    /// True only when opened with prefilled text (such as `⌘L` editing the current URL).
    private(set) var selectAllOnFocus: Bool = false

    /// Incremented whenever an off-main Ask text index build finishes so open overlays refresh.
    private(set) var chatIndexRevision: Int = 0

    @ObservationIgnored private weak var previousResponder: NSResponder?
    @ObservationIgnored private weak var previousWindow: NSWindow?
    @ObservationIgnored private weak var paletteTextField: NSTextField?
    @ObservationIgnored private var cachedHostFavicons: (spaceID: UUID?, tabCount: Int, map: [String: Data])?
    @ObservationIgnored private var cachedHistoryMeta:
        (spaceID: UUID?, count: Int, firstID: UUID?, map: [String: OrbitPaletteHistoryMetadata])?
    @ObservationIgnored private var chatIndex: ChatSearchIndex?
    @ObservationIgnored private var chatIndexSpaceID: UUID?
    @ObservationIgnored private var chatIndexGeneration: Int = 0
    @ObservationIgnored private var pendingChatIndexRevision: ChatIndexRevision?
    @ObservationIgnored private var chatIndexTask: Task<Void, Never>?
    @ObservationIgnored private var cachedDisplaySections: OrbitPaletteCachedSections?
    @ObservationIgnored private var cachedCommitSections: OrbitPaletteCachedSections?

    private struct ThreadContentRevision: Equatable, Sendable {
        let id: UUID
        let updatedAt: Date
        let title: String
        let contextLabel: String?
        let isCold: Bool
        let isListedChat: Bool
        let hasTurns: Bool
        let turnCount: Int
        let lastTurnID: UUID?
        let lastPromptLength: Int
        let lastReplyLength: Int

        init(_ thread: BrowserAskThread) {
            id = thread.id
            updatedAt = thread.updatedAt
            title = thread.title
            contextLabel = thread.contextLabel
            isCold = thread.isCold
            isListedChat = thread.isListedChat
            hasTurns = thread.hasTurns
            turnCount = thread.turnCount
            if thread.isCold {
                lastTurnID = thread.activeColdSummary?.stubTurnID
                lastPromptLength = thread.activeColdSummary?.lastPrompt?.utf8.count ?? 0
                lastReplyLength = thread.activeColdSummary?.lastPreview?.utf8.count ?? 0
            } else {
                let lastTurn = thread.turns.last
                lastTurnID = lastTurn?.id
                lastPromptLength = lastTurn?.prompt.utf8.count ?? 0
                lastReplyLength = lastTurn?.reply.utf8.count ?? 0
            }
        }
    }

    private struct ChatIndexRevision: Equatable, Sendable {
        let spaceID: UUID?
        let threads: [ThreadContentRevision]

        static func make(threads: [BrowserAskThread], spaceID: UUID?) -> Self {
            Self(spaceID: spaceID, threads: threads.map(ThreadContentRevision.init))
        }
    }

    /// Pre-lowercased index of visible chats built incrementally off-main from immutable thread snapshots.
    private struct ChatSearchIndex: Sendable {
        struct Entry: Sendable {
            let threadID: UUID
            let revision: ThreadContentRevision
            let title: String
            let titleBytes: [UInt8]
            let contextBytes: [UInt8]
            let words: [UInt8]
            let updatedAt: Date
        }

        let spaceID: UUID?
        let revision: ChatIndexRevision
        let entries: [Entry]
        let entriesByID: [UUID: Entry]

        static func build(
            from threads: [BrowserAskThread], revision: ChatIndexRevision, reusing previous: Self?
        ) -> Self {
            let priorByID = previous?.spaceID == revision.spaceID ? previous?.entriesByID : nil
            var entries: [Entry] = []
            entries.reserveCapacity(threads.count)
            var entriesByID: [UUID: Entry] = [:]
            entriesByID.reserveCapacity(threads.count)

            for (thread, threadRev) in zip(threads, revision.threads) {
                guard threadRev.isListedChat, threadRev.hasTurns || threadRev.contextLabel != nil else { continue }
                let entry: Entry
                if let existing = priorByID?[threadRev.id], existing.revision == threadRev {
                    entry = existing
                } else {
                    let title = threadRev.title.lowercased()
                    let context = threadRev.contextLabel?.lowercased() ?? ""
                    let words: String
                    if threadRev.isCold {
                        let parts = [thread.activeColdSummary?.lastPrompt, thread.activeColdSummary?.lastPreview]
                            .compactMap { $0 }
                        words = parts.joined(separator: " ").lowercased()
                    } else {
                        var buffer = ""
                        for turn in thread.turns {
                            if !buffer.isEmpty { buffer.append(" ") }
                            buffer.append(turn.prompt)
                            if !turn.reply.isEmpty {
                                buffer.append(" ")
                                buffer.append(turn.reply)
                            }
                        }
                        words = buffer.lowercased()
                    }
                    entry = Entry(
                        threadID: threadRev.id, revision: threadRev, title: title, titleBytes: Array(title.utf8),
                        contextBytes: Array(context.utf8), words: Array(words.utf8), updatedAt: threadRev.updatedAt)
                }
                entries.append(entry)
                entriesByID[entry.threadID] = entry
            }
            return Self(spaceID: revision.spaceID, revision: revision, entries: entries, entriesByID: entriesByID)
        }

        private static func contains(_ haystack: [UInt8], needle: [UInt8]) -> Bool {
            guard !needle.isEmpty else { return true }
            guard haystack.count >= needle.count else { return false }
            return haystack.withUnsafeBytes { h in
                needle.withUnsafeBytes { n in
                    memmem(h.baseAddress, h.count, n.baseAddress, n.count) != nil
                }
            }
        }

        func matches(
            for rawQuery: String, threadsByID: [UUID: BrowserAskThread], limit: Int
        ) -> [(thread: BrowserAskThread, score: Int)] {
            let lowered = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !lowered.isEmpty, limit > 0 else { return [] }
            let terms = lowered.split(whereSeparator: \.isWhitespace).map { Array($0.utf8) }
            guard !terms.isEmpty else { return [] }
            var found: [(thread: BrowserAskThread, score: Int, updatedAt: Date)] = []
            found.reserveCapacity(min(limit * 2, entries.count))
            for entry in entries {
                guard let thread = threadsByID[entry.threadID], thread.isListedChat else { continue }
                let score: Int
                if entry.title == lowered {
                    score = 400
                } else if entry.title.hasPrefix(lowered) {
                    score = 320
                } else if terms.allSatisfy({ Self.contains(entry.titleBytes, needle: $0) }) {
                    score = 240
                } else if !entry.contextBytes.isEmpty,
                    terms.allSatisfy({
                        Self.contains(entry.titleBytes, needle: $0) || Self.contains(entry.contextBytes, needle: $0)
                    })
                {
                    score = 160
                } else if !entry.words.isEmpty,
                    terms.allSatisfy({
                        Self.contains(entry.titleBytes, needle: $0) || Self.contains(entry.contextBytes, needle: $0)
                            || Self.contains(entry.words, needle: $0)
                    })
                {
                    score = 100
                } else {
                    continue
                }
                found.append((thread, score, entry.updatedAt))
            }
            found.sort { $0.score != $1.score ? $0.score > $1.score : $0.updatedAt > $1.updatedAt }
            return found.prefix(limit).map { ($0.thread, $0.score) }
        }
    }

    static func allowsSuggestions(_ query: String, isPrivate: Bool) -> Bool {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return !isPrivate && !text.isEmpty && text.count <= 80 && !text.hasPrefix(">")
            && !text.contains(where: \.isNewline) && !looksLikeAddress(text)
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

    /// Window coordinates of the complete toolbar item, including its accessories.
    var toolbarField: CGRect?

    // MARK: - Actions - Presentation

    func setPaletteTextField(_ field: NSTextField?) {
        paletteTextField = field
    }

    func open(
        mode explicitMode: OrbitCommandBarMode? = nil,
        canUseAsk: Bool = true,
        defaultMode: OrbitCommandBarMode = BrowserDeviceAppearanceStore.shared.defaultCommandBarMode,
        opensInNewTab: Bool = false,
        initialQuery: String = "",
        attachPage: Bool = true
    ) {
        if !isPresented {
            previousWindow = NSApp.keyWindow
            let responder = previousWindow?.firstResponder
            previousResponder = (responder as? NSTextView)?.delegate as? NSControl ?? responder
            heldModifiers = []
            invalidateResultCaches()
        }
        if isPresented && mode == .ask { askDraft = query }

        let requested = explicitMode ?? defaultMode
        let resolved: OrbitCommandBarMode = (requested == .ask && canUseAsk) ? .ask : .search
        mode = resolved
        self.opensInNewTab = opensInNewTab
        if initialQuery.isEmpty && resolved == .ask {
            query = askDraft
            selectAllOnFocus = false
        } else {
            query = initialQuery
            selectAllOnFocus = !initialQuery.isEmpty
        }
        openedAddress = resolved == .search ? initialQuery : ""
        attachesActivePage = attachPage
        selectedID = nil
        allowsInlineCompletion = false
        revealsMatches =
            resolved == .ask || (!selectAllOnFocus && !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        isPresented = true
        focusRevision &+= 1
    }

    func selection(in ids: [String]) -> String? {
        guard revealsMatches else { return nil }
        if let selectedID { return ids.contains(selectedID) ? selectedID : nil }
        return query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : ids.first
    }

    func reselectLocation() {
        revealsMatches = false
        selectedID = nil
        allowsInlineCompletion = false
        selectAllOnFocus = true
        focusRevision &+= 1
    }

    func clearAskDraft() {
        askDraft = ""
        if mode == .ask { query = "" }
    }

    /// Clears both the Ask draft and any live query when the active Space changes or locks.
    func resetForSpaceChange() {
        askDraft = ""
        query = ""
        openedAddress = ""
        selectAllOnFocus = false
        invalidateResultCaches()
    }

    /// Drops cached host favicons, normalized history metadata, displayed sections, and Ask index for this session.
    func invalidateResultCaches() {
        cachedHostFavicons = nil
        cachedHistoryMeta = nil
        cachedDisplaySections = nil
        cachedCommitSections = nil
        resetChatIndex()
    }

    private func resetChatIndex() {
        chatIndexTask?.cancel()
        chatIndexTask = nil
        chatIndexGeneration &+= 1
        chatIndexSpaceID = nil
        pendingChatIndexRevision = nil
        chatIndex = nil
    }

    func cachedSections(for key: OrbitPaletteSectionCacheKey) -> OrbitPaletteCachedSections? {
        let slot = key.forDisplay ? cachedDisplaySections : cachedCommitSections
        guard let slot, slot.key == key else { return nil }
        return slot
    }

    func storeSections(_ value: OrbitPaletteCachedSections) {
        if value.key.forDisplay {
            cachedDisplaySections = value
        } else {
            cachedCommitSections = value
        }
    }

    /// Searches visible chats using an incrementally built off-main index keyed by content revision.
    func matchingChats(
        for query: String, in threads: [BrowserAskThread], spaceID: UUID?, limit: Int
    ) -> [(thread: BrowserAskThread, score: Int)] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, limit > 0 else { return [] }
        if chatIndexSpaceID != spaceID {
            resetChatIndex()
            chatIndexSpaceID = spaceID
        }
        let revision = ChatIndexRevision.make(threads: threads, spaceID: spaceID)
        if chatIndex?.revision != revision, pendingChatIndexRevision != revision {
            chatIndexTask?.cancel()
            chatIndexGeneration &+= 1
            let generation = chatIndexGeneration
            let previous = chatIndex
            let snapshot = threads
            pendingChatIndexRevision = revision
            chatIndexTask = Task.detached(priority: .userInitiated) { [weak self] in
                let built = ChatSearchIndex.build(from: snapshot, revision: revision, reusing: previous)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self, !Task.isCancelled, self.chatIndexGeneration == generation,
                        self.chatIndexSpaceID == spaceID
                    else { return }
                    self.chatIndex = built
                    self.pendingChatIndexRevision = nil
                    self.chatIndexTask = nil
                    self.chatIndexRevision &+= 1
                }
            }
        }
        guard let index = chatIndex, index.spaceID == spaceID else { return [] }
        var threadsByID: [UUID: BrowserAskThread] = [:]
        threadsByID.reserveCapacity(threads.count)
        for thread in threads { threadsByID[thread.id] = thread }
        return index.matches(for: trimmed, threadsByID: threadsByID, limit: limit)
    }

    /// Returns cached host->favicon data for the open session, rebuilding only when Space or tab count changes.
    func hostFavicons(in model: BrowserRootModel) -> [String: Data] {
        let spaceID = model.browser.shownSpace?.id
        let totalTabs = model.browser.spaceModels.reduce(0) { total, space in
            model.spaceAccess.isLocked(space) ? total : total + space.tabs.models.count + space.archive.entries.count
        }
        if let cached = cachedHostFavicons, cached.spaceID == spaceID, cached.tabCount == totalTabs {
            return cached.map
        }
        var map: [String: Data] = [:]
        let favicons = model.browser.core.state.favicons
        for space in model.browser.spaceModels where !model.spaceAccess.isLocked(space) {
            for tab in space.tabs.models {
                guard let url = tab.url,
                    let data = favicons.icon(of: tab.id)?.data,
                    let host = OrbitPaletteCompletionHelper.normalizedHost(for: url),
                    map[host] == nil
                else { continue }
                map[host] = data
            }
            for entry in space.archive.entries {
                guard let url = entry.tab.url,
                    let data = favicons.icon(of: entry.tab.id)?.data,
                    let host = OrbitPaletteCompletionHelper.normalizedHost(for: url),
                    map[host] == nil
                else { continue }
                map[host] = data
            }
        }
        cachedHostFavicons = (spaceID, totalTabs, map)
        return map
    }

    /// Returns cached normalized history metadata, avoiding URLComponents parsing on every keystroke or render.
    func historyMetadata(for entries: [HistoryEntryState], spaceID: UUID?) -> [String: OrbitPaletteHistoryMetadata] {
        let firstID = entries.first?.id
        if let cached = cachedHistoryMeta, cached.spaceID == spaceID, cached.count == entries.count,
            cached.firstID == firstID
        {
            return cached.map
        }
        let map = OrbitPaletteCompletionHelper.historyMetadata(for: entries)
        cachedHistoryMeta = (spaceID, entries.count, firstID, map)
        return map
    }

    func setMode(_ next: OrbitCommandBarMode, canUseAsk: Bool) {
        let resolved: OrbitCommandBarMode = (next == .ask && canUseAsk) ? .ask : .search
        guard resolved != mode else { return }
        selectAllOnFocus = false
        if mode == .ask {
            askDraft = query
            if query.isEmpty, !openedAddress.isEmpty {
                query = openedAddress
                selectAllOnFocus = true
            }
        } else if query.isEmpty || query == openedAddress {
            query = askDraft
        }
        mode = resolved
        focusRevision &+= 1
    }

    /// Two-way `Tab` mode switch (`Search <-> Ask`). Returns `false` when unavailable or browsing `>` commands.
    @discardableResult
    func toggleMode(canUseAsk: Bool) -> Bool {
        guard canUseAsk else { return false }
        if mode == .search && query.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix(">") {
            return false
        }
        setMode(mode.toggled, canUseAsk: canUseAsk)
        return true
    }

    func dismiss(restoreFocus: Bool = true) {
        if mode == .ask { askDraft = query }
        let window = previousWindow
        let responder = previousResponder
        let field = paletteTextField
        previousWindow = nil
        previousResponder = nil
        isPresented = false
        toolbarField = nil
        revealsMatches = false

        guard restoreFocus,
            let window,
            window.isKeyWindow,
            window.attachedSheet == nil,
            NSApp.modalWindow == nil,
            let responder,
            (responder === window) || ((responder as? NSView)?.window === window)
        else { return }
        let current = window.firstResponder
        guard
            current == nil
                || current === window
                || (field != nil && (current === field || current === field?.currentEditor()))
        else { return }
        window.makeFirstResponder(responder)
    }
}

/// Hears a clean double-tap of Option (`⌥⌥`) in the window it is in.
private struct OrbitOptionDoubleTapHost: NSViewRepresentable {
    // MARK: - Types

    final class AnchorView: OrbitEventMonitorView {
        // MARK: - Static Variables

        private static let maximumHoldDuration: TimeInterval = 0.35
        private static let maximumDoubleTapInterval: TimeInterval = 0.40
        private static let relevantModifiers: NSEvent.ModifierFlags = [.option, .command, .control, .shift]

        // MARK: - Variables

        var onDoubleTap: @MainActor () -> Void = {}
        private var optionDownTimestamp: TimeInterval?
        private var lastCleanReleaseTimestamp: TimeInterval?

        override var events: NSEvent.EventTypeMask { [.flagsChanged, .keyDown] }

        // MARK: - Actions

        override func handle(_ event: NSEvent) -> Bool {
            hear(event)
            return false
        }

        private func hear(_ event: NSEvent) {
            guard event.type == .flagsChanged, let window, window.isKeyWindow, event.window === window else {
                reset()
                return
            }

            let flags = event.modifierFlags.intersection(Self.relevantModifiers)
            if flags == [.option] {
                optionDownTimestamp = optionDownTimestamp ?? event.timestamp
            } else if flags.isEmpty {
                guard let downTime = optionDownTimestamp else { return }
                optionDownTimestamp = nil
                guard event.timestamp - downTime <= Self.maximumHoldDuration else {
                    lastCleanReleaseTimestamp = nil
                    return
                }
                if let prev = lastCleanReleaseTimestamp, event.timestamp - prev <= Self.maximumDoubleTapInterval {
                    reset()
                    onDoubleTap()
                } else {
                    lastCleanReleaseTimestamp = event.timestamp
                }
            } else {
                reset()
            }
        }

        private func reset() {
            optionDownTimestamp = nil
            lastCleanReleaseTimestamp = nil
        }
    }

    // MARK: - Variables

    let onDoubleTap: @MainActor () -> Void

    // MARK: - Actions

    func makeNSView(context: Context) -> AnchorView { AnchorView() }

    func updateNSView(_ view: AnchorView, context: Context) { view.onDoubleTap = onDoubleTap }

    static func dismantleNSView(_ view: AnchorView, coordinator: ()) { view.stop() }
}

extension View {
    /// Attaches a window-scoped double-tap Option (`⌥⌥`) detector to this view's enclosing window.
    func orbitOptionDoubleTap(perform action: @escaping @MainActor () -> Void) -> some View {
        background(
            OrbitOptionDoubleTapHost(onDoubleTap: action)
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        )
    }
}

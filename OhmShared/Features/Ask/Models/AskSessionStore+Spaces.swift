import Foundation

/// Which chats a Space has, and the one it shows. A chat lives in one Space: its pages open there, and it follows that
/// Space's memory. A chat on screen is always one of the Space on screen, since what shows is
/// asked for by Space.
extension AskSessionStore {
    // MARK: - Types

    /// What a Space shows in its sidebar or its Ask tab.
    enum Shown: Equatable {
        case chat(UUID)
        case new
    }

    // MARK: - Actions - Visibility

    /// The Space `chat` lives in: its own while that is there, or else the default one, so none is ever lost.
    func spaceID(of chat: BrowserAskThread) -> UUID? {
        homeSpaceID.map { $0(chat.spaceID) } ?? chat.spaceID
    }

    /// Whether `chat` may show at all. One that lives in a locked Space or holds a page of one may not.
    func isVisible(_ chat: BrowserAskThread) -> Bool {
        let lookup = spaceIDForTab ?? { _ in nil }
        return areUnlocked(chat.touchedSpaceIDs(spaceIDForTab: lookup).union([spaceID(of: chat)]))
    }

    /// Whether a problem report may tell how `chat` went. One that touched a private or a locked Space may not.
    func canReport(_ chat: BrowserAskThread) -> Bool { isVisible(chat) && !touchesPrivateSpace(chat) }

    func visibleThread(_ id: UUID) -> BrowserAskThread? {
        thread(id).flatMap { isVisible($0) ? $0 : nil }
    }

    /// Returns visible thread metadata without decoding a cold archive on the main actor.
    func visibleThreadMetadata(_ id: UUID) -> BrowserAskThread? {
        threadMetadata(id).flatMap { isVisible($0) ? $0 : nil }
    }

    /// Every chat of every Space that isn't locked.
    var visibleThreads: [BrowserAskThread] {
        threads.filter { !$0.isArchived && !$0.isEphemeralOffload && isVisible($0) }
    }

    /// The chats that may say where the next one goes: the ones in sight here and on their Mac, and none of a
    /// private Space.
    var routingThreads: [BrowserAskThread] { visibleThreads.filter { !$0.isWithheld && !touchesPrivateSpace($0) } }

    /// The chats of Space `spaceID` that anything was said in, most recent first.
    func chats(in spaceID: UUID) -> [BrowserAskThread] {
        visibleThreads.filter { $0.isListedChat && $0.hasTurns && self.spaceID(of: $0) == spaceID }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    /// Whether none of `spaceIDs` is locked. Nil stands for no Space in particular.
    func areUnlocked(_ spaceIDs: Set<UUID?>) -> Bool {
        let spaceIDs = spaceIDs.compactMap(\.self)
        guard let isSpaceLocked else { return spaceIDs.isEmpty }
        return !spaceIDs.contains(where: isSpaceLocked)
    }

    // MARK: - Actions - Showing

    /// Ensures cold local threads hydrate asynchronously and deferred stale remote threads refresh.
    func ensureChatLoaded(_ id: UUID) {
        guard let meta = threadMetadataSnapshot(id) else { return }
        if meta.isCold {
            requestAsyncHydration(id)
        } else {
            touchHydrated(id)
        }
        if staleRemoteVersions[id] != nil {
            Task { @MainActor [weak self] in await self?.loadTurns(of: id) }
        }
    }

    /// The chat Space `spaceID` shows: the one chosen there, or else its last one that isn't settled. Nil is a new one.
    func current(in spaceID: UUID?) -> BrowserAskThread? {
        guard let spaceID, areUnlocked([spaceID]), shown[spaceID] != .new else { return nil }
        access(keyPath: \.threads)
        let candidate: BrowserAskThread?
        if case .chat(let id) = shown[spaceID],
            let meta = threadMetadataSnapshot(id), isVisible(meta), self.spaceID(of: meta) == spaceID
        {
            candidate = meta
        } else {
            candidate = visibleThreads.first { $0.isListedChat && !$0.isSettled && self.spaceID(of: $0) == spaceID }
        }
        guard let meta = candidate else { return nil }
        if meta.isCold {
            if let cached = threadArchiveCoordinator.cachedTurns(for: meta.id) {
                touchHydrated(meta.id)
                var hydrated = meta
                hydrated.turns = cached
                hydrated.coldSummary = nil
                return hydrated
            }
            requestAsyncHydration(meta.id)
        } else {
            touchHydrated(meta.id)
        }
        return meta
    }

    /// Makes chat `id` the one its Space shows without blocking the main actor on disk I/O.
    func show(_ id: UUID) {
        guard let chat = threadMetadata(id), isVisible(chat), let spaceID = spaceID(of: chat) else { return }
        shown[spaceID] = .chat(id)
        ensureChatLoaded(id)
        markRead(id)
        // One that couldn't take its results when they came, as in a locked Space, takes them now.
        if chat.owesWake { flushPendingWakes(in: id) }
    }

    func showNew(in spaceID: UUID?) {
        if let spaceID { shown[spaceID] = .new }
    }

    /// Remembers the chat Space `spaceID` shows as the one beside tab `tabID`.
    func keepChat(besideTab tabID: UUID?, in spaceID: UUID?) {
        if let tabID { chatsBesideTabs[tabID] = current(in: spaceID)?.id }
    }

    /// The chat of Space `spaceID` that was beside tab `tabID` last, or one about it.
    func chat(besideTab tabID: UUID, in spaceID: UUID) -> BrowserAskThread? {
        let chats = visibleThreads.filter { self.spaceID(of: $0) == spaceID }
        return chats.first { $0.id == chatsBesideTabs[tabID] }
            ?? chats.first { $0.isListedChat && $0.boundTabID == tabID }
    }

    /// Makes Space `spaceID` show the chat beside tab `tabID`, or else a new one.
    func showChat(besideTab tabID: UUID?, in spaceID: UUID?) {
        guard let tabID, let spaceID else { return showNew(in: spaceID) }
        if let chat = chat(besideTab: tabID, in: spaceID) { show(chat.id) } else { showNew(in: spaceID) }
    }

    /// Holds what Space `spaceID` shows still, whichever of its chats goes on meanwhile.
    func settleOnCurrent(in spaceID: UUID?) {
        guard let spaceID, areUnlocked([spaceID]) else { return }
        let chosen = current(in: spaceID)
        let current = chosen.map { Shown.chat($0.id) } ?? .new
        if shown[spaceID] != current { shown[spaceID] = current }
        if let id = chosen?.id { ensureChatLoaded(id) }
    }

    // MARK: - Actions - Moving

    /// Moves chat `id` to Space `spaceID`, where it goes on from its next message. A running one stays until it is done.
    func move(_ id: UUID, to spaceID: UUID) {
        guard let chat = visibleThread(id), !chat.isRunning, areUnlocked([spaceID]) else { return }
        place(id, in: spaceID)
        tellMac(of: id) { $0.spaceID = spaceID }
    }

    /// Hands the chats of Space `spaceID`, which goes, to `heirID`. One that asked for the
    /// device's owner has no heir and takes them with it.
    func spaceWent(_ spaceID: UUID, to heirID: UUID?) {
        for chat in threads where chat.spaceID == spaceID {
            if let heirID { place(chat.id, in: heirID) } else { deleteThread(chat.id) }
        }
        shown[spaceID] = nil
        composers[spaceID] = nil
        composersSetAside[spaceID] = nil
        saveDrafts()
        lastFolders[spaceID] = nil
    }
}

extension BrowserStore {
    /// The Space `chat` lives in, when that isn't the one this window shows.
    func otherSpace(of chat: BrowserAskThread, in ask: AskSessionStore) -> SpaceModel? {
        ask.spaceID(of: chat).flatMap { $0 == shownSpace?.id ? nil : spaceModel($0) }
    }
}

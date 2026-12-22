import AppKit
import OhmAgentRuntime

// MARK: - Types

/// The way back from what an agent set up, which the window's Undo and the notice share: whichever comes first takes it.
@MainActor
private final class OhmSpaceSetupUndo {
    // MARK: - Variables

    private var steps: [@MainActor () async -> Void] = []

    // MARK: - Actions

    func add(_ step: @escaping @MainActor () async -> Void) { steps.append(step) }

    func perform() {
        let steps = steps
        self.steps = []
        Task { for step in steps.reversed() { await step() } }
    }
}

/// An agent setting up a Space: its tabs, folders, chat and note. Each part is a core intent of the person's own that
/// names no window, so none moves to what is made, and a locked Space or a private window is out of reach as in the rest
/// of the bridge.
extension OhmOhmBrowserBridge {
    // MARK: - Actions - Finding

    func spaceContents(of name: String, includingChats: Bool) async throws -> AgentSpaceContents? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let named = application.browser.core.state.workspaces.values.filter(\.kind.keepsAppPreferences)
            .flatMap(\.spaces.models)
            .filter {
                $0.id == UUID(uuidString: name)
                    || $0.settings.name.localizedCaseInsensitiveCompare(name) == .orderedSame
            }
        guard !named.isEmpty else {
            guard UUID(uuidString: name) == nil else {
                throw AgentDispatchError.invalidArguments("No Space has the ID \(name).")
            }
            return nil
        }
        let open = named.filter { space in spaces().contains { $0 === space } }
        guard let space = open.first else {
            throw AgentDispatchError.blockedByPolicy("“\(name)” is locked, and only the person can unlock it.")
        }
        guard open.count == 1 else {
            throw AgentDispatchError.invalidArguments("Several Spaces are named “\(name)”. Pass the ID of one.")
        }
        let chats = includingChats ? application.ohm.activate().ask.threads : []
        return AgentSpaceContents(
            id: space.id, name: space.settings.name,
            symbol: space.settings.branding?.iconStyle == .simpleSymbol ? space.settings.symbol : nil,
            color: space.settings.accent.name,
            pages: (space.tabs.models.filter { $0.placement != .pinned } + space.shownPins).compactMap { tab in
                guard tab.nativeView == nil,
                    let place = SpaceSetup.Place.allCases.first(where: { $0.placement == tab.placement })
                else { return nil }
                return AgentSpaceContents.Page(
                    id: tab.id, addresses: [tab.savedURL, tab.url].compactMap(\.self), place: place,
                    folder: tab.folderID.flatMap(space.folders.model)?.title)
            },
            chats: chats.filter { $0.spaceID == space.id && $0.hostDeviceID == nil && !$0.isArchived }.map {
                AgentSpaceContents.Chat(id: $0.id, folder: $0.workspacePath, messages: $0.turns.map(\.prompt))
            })
    }

    // MARK: - Actions - Setting Up

    func setUpSpace(
        _ changes: SpaceSetupChanges,
        remember: @Sendable (UUID) async throws -> (note: SpaceSetupReport.Item, forget: @Sendable () async -> Void)?
    ) async throws -> SpaceSetupReport {
        let store = normalWindowModels().first?.browser ?? application.browser
        let workspaceID = store.family.workspaceID
        let undo = OhmSpaceSetupUndo()
        let spaceID = changes.spaceID ?? UUID()
        if changes.spaceID == nil {
            try store.family.commit(
                CreateSpace(workspaceID: workspaceID, windowID: UUID(), spaceID: spaceID), from: store)
            undo.add { [application] in
                // What the person put there since keeps the Space.
                guard store.spaceModel(spaceID)?.tabs.models.allSatisfy(\.isStartPage) == true else { return }
                try? await store.deleteSpace(spaceID, dataDeleter: application.pagePoolRegistry)
            }
        }
        guard let space = spaces().first(where: { $0.id == spaceID }) else {
            throw AgentDispatchError.blockedByPolicy("The Space is locked, and only the person can unlock it.")
        }
        try dress(space, as: changes, in: store, undo: undo)

        var report = SpaceSetupReport(changes, in: spaceID)
        for page in changes.added {
            report.pages.append(
                Self.report(page, "added") {
                    let id = UUID()
                    let title =
                        page.title ?? URL(string: page.url).flatMap { $0.isFileURL ? $0.lastPathComponent : nil }
                    try store.family.commit(
                        OpenTab(
                            workspaceID: workspaceID, windowID: UUID(), spaceID: spaceID, tabID: id,
                            content: TabContent(address: page.url, view: nil, title: title),
                            placement: page.place.placement, afterTabID: nil, shows: false, placesAsNewTab: false,
                            savesInSavedFolder: false), from: store)
                    undo.add {
                        _ = store.family.send(
                            DeleteTab(
                                workspaceID: workspaceID, windowID: store.windowID, spaceID: spaceID, tabID: id),
                            from: store)
                    }
                    if page.folder != nil { try move(id, to: page, in: space, of: store, undo: undo) }
                    return id
                })
        }
        for placed in changes.moved {
            report.pages.append(
                Self.report(placed.page, "moved") {
                    guard let tab = space.tabs.model(placed.id) else { throw BrowserBridgeError.tabNotFound(placed.id) }
                    let (placement, folderID) = (tab.placement, tab.folderID)
                    try move(placed.id, to: placed.page, in: space, of: store, undo: undo)
                    undo.add { _ = store.moveSessionTab(placed.id, in: spaceID, to: placement, folderID: folderID) }
                    return placed.id
                })
        }
        if let chat = changes.chat {
            let ask = application.ohm.activate().ask
            let id = ask.startThread(workspacePath: chat.folder, select: false).id
            ask.bindThread(id, toTab: nil, spaceID: spaceID)
            if let message = chat.message { ask.send(message, in: id) }
            undo.add { ask.deleteThread(id) }
            report.chat = SpaceSetupReport.Item(id: id.uuidString, status: "started")
        }
        do {
            if let kept = try await remember(spaceID) {
                report.note = kept.note
                undo.add { await kept.forget() }
            }
        } catch {
            report.note = SpaceSetupReport.Item(id: "", status: "failed: \(error)")
        }
        offer(undo, for: space.settings.name, isNew: changes.spaceID == nil)
        return report
    }

    /// Gives `space` the name, symbol and color `changes` has for it.
    private func dress(
        _ space: SpaceModel, as changes: SpaceSetupChanges, in store: BrowserStore, undo: OhmSpaceSetupUndo
    )
        throws
    {
        let (workspaceID, spaceID) = (store.family.workspaceID, space.id)
        let (name, symbol, accent) = (space.settings.name, space.settings.symbol, space.settings.accent)
        let look = space.settings.branding
        let newAccent = changes.color.flatMap { color in SpaceAccent.all.first { $0.name == color } } ?? accent
        if changes.spaceID == nil || changes.newName != nil || changes.symbol != nil || newAccent != accent {
            try store.family.commit(
                SetSpaceIdentity(
                    workspaceID: workspaceID, spaceID: spaceID,
                    name: changes.newName ?? (changes.spaceID == nil ? changes.spaceName : name),
                    symbol: changes.symbol ?? symbol, accent: newAccent), from: store)
            undo.add { store.updateSpaceIdentity(spaceID, name: name, symbol: symbol, accent: accent) }
        }
        guard changes.symbol != nil || newAccent != accent else { return }
        var newLook = newAccent == accent ? look ?? accent.house : newAccent.house
        if changes.symbol != nil || look?.iconStyle == .simpleSymbol { newLook.iconStyle = .simpleSymbol }
        try store.family.commit(
            SetSpaceBranding(workspaceID: workspaceID, spaceID: spaceID, branding: newLook), from: store)
        guard let look else { return }
        undo.add {
            _ = store.family.send(
                SetSpaceBranding(workspaceID: workspaceID, spaceID: spaceID, branding: look), from: store)
        }
    }

    /// Moves tab `id` to where `page` belongs, in its folder, made when the Space has none of that name.
    private func move(
        _ id: UUID, to page: SpaceSetup.Page, in space: SpaceModel, of store: BrowserStore, undo: OhmSpaceSetupUndo
    ) throws {
        var folderID: UUID?
        if let title = page.folder {
            folderID = space.folders.models.first { $0.location == .saved && $0.title == title }?.id
            if folderID == nil, let made = store.addFolder(title: title, in: space.id) {
                folderID = made
                undo.add {
                    guard !space.tabs.models.contains(where: { $0.folderID == made }) else { return }
                    store.deleteFolder(made, in: space.id)
                }
            }
        }
        try store.family.commit(
            MoveTab(
                workspaceID: store.family.workspaceID, spaceID: space.id, tabID: id, placement: page.place.placement,
                folderID: folderID, beforeTabID: nil, leavesSplit: false), from: store)
    }

    private static func report(_ page: SpaceSetup.Page, _ status: String, _ change: () throws -> UUID)
        -> SpaceSetupReport.Page
    {
        do { return SpaceSetupReport.Page(page, tabID: try change(), status: status) } catch {
            return SpaceSetupReport.Page(page, tabID: nil, status: "failed: \(error.localizedDescription)")
        }
    }

    // MARK: - Actions - Undo

    /// Says in the front window what was set up, with a way back that Edit › Undo keeps once the notice is gone.
    private func offer(_ undo: OhmSpaceSetupUndo, for name: String, isNew: Bool) {
        guard let model = normalWindowModels().first else { return }
        let window = model.pages.presentationWindow
        let undoManager = window?.undoManager
        // The action keeps `undo`, which the undo manager alone would not.
        undoManager?.registerUndo(withTarget: undo) { [undo] _ in MainActor.assumeIsolated { undo.perform() } }
        undoManager?.setActionName(String(localized: "Set Up Space"))
        (window as? BrowserMacWindow)?.undoLeadsPage = true
        model.chrome.showNotice(
            BrowserNotice(
                message: isNew ? String(localized: "“\(name)” Added") : String(localized: "“\(name)” Changed"),
                systemImage: "square.grid.2x2",
                action: BrowserNoticeAction(title: String(localized: "Undo")) { [weak undoManager] in
                    undoManager?.removeAllActions(withTarget: undo)
                    undo.perform()
                }))
    }
}

extension SpaceSetup.Place {
    // MARK: - Variables

    fileprivate var placement: TabPlacement {
        switch self {
        case .pinned: .pinned
        case .saved: .saved
        case .open: .current
        }
    }
}

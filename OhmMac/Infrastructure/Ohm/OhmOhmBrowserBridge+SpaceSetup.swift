import AppKit
import OhmAgentRuntime
import OhmCore

/// An agent setting up a Space: its tabs, folders, chat, note, instructions and project folder. Each part is a core intent of the person's own that
/// names no window, so none moves to what is made, and a locked Space or a private window is out of reach as in the rest
/// of the bridge.
extension OhmOhmBrowserBridge {
    // MARK: - Actions - Finding

    func spaceToShare() async -> AgentSpaceSummary? {
        guard let space = workingSpace, spaces().contains(where: { $0 === space }) else { return nil }
        return AgentSpaceSummary(id: space.id, name: space.settings.name)
    }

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
            }, instructions: space.settings.instructions, folder: BrowserSpaceFolders.shared[space.id])
    }

    // MARK: - Actions - Setting Up

    func setUpSpace(
        _ changes: SpaceSetupChanges,
        remember: @Sendable (UUID) async throws -> (note: SpaceSetupReport.Item, forget: @Sendable () async -> Void)?
    ) async throws -> SpaceSetupReport {
        let store = normalWindowModels().first?.browser ?? application.browser
        let workspaceID = store.family.workspaceID
        let undo = OhmAgentUndo()
        let spaceID = changes.spaceID ?? UUID()
        if changes.spaceID == nil {
            try store.addSpace(spaceID, sharingWith: changes.partner?.id, shows: false)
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
        if let instructions = changes.instructions {
            let old = space.settings.instructions
            try store.setInstructions(instructions, in: spaceID)
            undo.add { try? store.setInstructions(old, in: spaceID) }
        }
        if let folder = changes.folder {
            let old = BrowserSpaceFolders.shared[spaceID]
            BrowserSpaceFolders.shared[spaceID] = folder
            undo.add { BrowserSpaceFolders.shared[spaceID] = old }
        }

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
        let name = space.settings.name
        offer(
            undo, named: String(localized: "Set Up Space"), systemImage: "square.grid.2x2",
            message: changes.spaceID == nil
                ? String(localized: "“\(name)” Added") : String(localized: "“\(name)” Changed"))
        return report
    }

    /// Gives `space` the name, symbol and color `changes` has for it.
    private func dress(
        _ space: SpaceModel, as changes: SpaceSetupChanges, in store: BrowserStore, undo: OhmAgentUndo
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
        _ id: UUID, to page: SpaceSetup.Page, in space: SpaceModel, of store: BrowserStore, undo: OhmAgentUndo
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

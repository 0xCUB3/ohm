import Foundation
import OhmCore

/// A folder a chat works in, or none, and the Mac it is on: this one while `hostID` is nil.
struct AskFolder: Hashable, Identifiable {
    // MARK: - Variables

    var hostID: UUID?
    var path: String?

    var id: Self { self }
    var name: String { path.map { ($0 as NSString).lastPathComponent } ?? String(localized: "No Folder") }
    /// The way to it from its Mac's home folder.
    var place: String { path.map { Self.short(($0 as NSString).deletingLastPathComponent) } ?? "" }

    // MARK: - Actions

    static func short(_ path: String) -> String { path.replacing(/^\/Users\/[^\/]+/, with: "~") }
}

/// The folders chats have worked in, which are the ones to choose from.
extension AskSessionStore {
    /// Every folder a chat used on `macs`, this one being nil, the one used last first. None is of a locked Space's
    /// chat, or gone from this Mac.
    func recentFolders(on macs: Set<UUID?>) -> [AskFolder] {
        let told = macModels.flatMap { mac, models in
            (models.folders ?? [:]).map { (folder: AskFolder(hostID: mac, path: $0.key), usedAt: $0.value) }
        }
        return folders(used: folderUses(by: threads.filter(isVisible)) + told, on: macs)
    }

    /// The folder of each of `chats` that was sent, and when.
    func folderUses(by chats: [BrowserAskThread]) -> [(folder: AskFolder, usedAt: Date)] {
        chats.filter { !$0.isDelegatedChild && ($0.hasTurns || $0.remoteSessionID != nil) }.map {
            (folder: AskFolder(hostID: $0.hostDeviceID, path: $0.workspacePath), usedAt: $0.updatedAt)
        }
    }

    /// Each folder of `uses` on `macs` once, the one used last first, without any that is gone or off the list.
    func folders(used uses: [(folder: AskFolder, usedAt: Date)], on macs: Set<UUID?>) -> [AskFolder] {
        var seen = Set<AskFolder>()
        var localToCheck: [String] = []
        let result = uses.sorted { $0.usedAt > $1.usedAt }.map { resolved($0.folder) }.filter { folder in
            guard let path = folder.path, macs.contains(folder.hostID), seen.insert(folder).inserted,
                entry(of: folder).settings.isRemoved != true
            else { return false }
            guard folder.hostID == nil else { return true }
            if let available = folderAvailability[path] {
                return available
            }
            localToCheck.append(path)
            return true
        }
        if !localToCheck.isEmpty { scheduleFolderRefresh(for: localToCheck) }
        return result
    }

    /// Reads which folders the chats of each linked Mac use. A device that runs none itself has their chats already.
    func hearFolders() async {
        guard runsLocally else { return }
        await withDiscardingTaskGroup { group in
            for mac in deviceLink.pairedMacs where mac.isReachable {
                group.addTask { await self.hearFolders(of: mac.id) }
            }
        }
    }

    func hearFolders(of mac: UUID) async {
        let generation = macGenerations[mac, default: 0]
        let wasPaired = deviceLink.pairedMacs.contains { $0.id == mac }
        guard let list = try? await remote.chats(on: mac),
            folderSessionRemainsCurrent(mac, generation: generation, wasPaired: wasPaired)
        else { return }
        noteWithheld(in: list.chats, from: mac)
        save()
        macModels[mac, default: .init()].entries = list.folders
        macModels[mac]?.folders = Dictionary(
            list.chats.filter { !$0.thread.isDelegatedChild }.compactMap { chat in
                chat.thread.workspacePath.map { ($0, chat.thread.updatedAt) }
            },
            uniquingKeysWith: max)
        saveMacModelsSoon()
    }

    /// Does what `request` asks in the folders of Mac `mac`, or answers nil when it says no. Throws when it can't be
    /// reached, or is no longer linked by the time it answers.
    func browseFolders(_ request: FolderBrowseRequest, on mac: UUID) async throws -> FolderListing? {
        let generation = macGenerations[mac, default: 0]
        let wasPaired = deviceLink.pairedMacs.contains { $0.id == mac }
        try Task.checkCancellation()
        let listing = try await remote.browseFolders(request, on: mac)
        guard folderSessionRemainsCurrent(mac, generation: generation, wasPaired: wasPaired) else {
            try Task.checkCancellation()
            throw URLError(.cannotConnectToHost)
        }
        return listing
    }

    private func folderSessionRemainsCurrent(_ mac: UUID, generation: Int, wasPaired: Bool) -> Bool {
        guard !Task.isCancelled, macGenerations[mac, default: 0] == generation else { return false }
        return !wasPaired || deviceLink.pairedMacs.contains { $0.id == mac }
    }

    /// Has chat `id`, or the new one of Space `id`, work in `folder`, on that folder's Mac, where the chat moves with what
    /// was said. A running chat stays on its Mac. One nobody wrote in yet takes the agent the folder's chats start with,
    /// unless the person chose a model for it that the folder's Mac has too.
    func setFolder(_ folder: AskFolder, for id: UUID?) {
        // Another way to a folder there is shows that folder's own permissions at once.
        _ = resolvedCanonical(folder)
        guard let id, let chat = threadMetadata(id) else {
            let chosen = chosenModel(for: id, from: newChatHostID(nil, from: composers[id]), to: folder.hostID)
            composers[id, default: .init()].destination = chosen ?? .init()
            composers[id]?.destination.folder = folder
            return
        }
        let chosen = chosenModel(for: id, from: chat.hostDeviceID, to: folder.hostID)
        if chat.hostDeviceID != folder.hostID {
            guard !chat.hasTurns else {
                guard let mac = macs(toMove: id).first(where: { $0.id == folder.hostID }) else { return }
                return move(id, to: mac, bringsFolder: false, path: folder.path)
            }
            setHost(folder.hostID, for: id)
        }
        guard let chat = threadMetadata(id), chat.hostDeviceID == folder.hostID else { return }
        setWorkspace(folder.path, for: id)
        guard !chat.hasTurns else { return }
        let settings = entry(of: folder).settings
        let (providerID, modelID, effortID) =
            chosen.map { ($0.providerID, $0.modelID, $0.effortID) }
            ?? (settings.providerID, settings.modelID, settings.effortID)
        composers[id]?.destination = chosen ?? .init()
        guard let providerID else { return }
        update(id, content: false) { ($0.providerID, $0.modelID, $0.effortID) = (providerID, modelID, effortID) }
    }

    /// What the person chose to answer composer `id`, where it stays on Mac `from` or Mac `to` has it too.
    private func chosenModel(for id: UUID?, from: UUID?, to: UUID?) -> AskComposer.Destination? {
        guard let chosen = composers[id]?.destination, chosen.providerID != nil,
            from == to || provider(chosen.providerID, for: to)?.offers(chosen.modelID) == true
        else { return nil }
        return chosen
    }
}

// MARK: - Entries

/// What each folder is to the person: the name, icon and agent they gave it, and which checkouts are one repository.
extension AskSessionStore {
    /// `folder` by the one path every way to it leads to, on this Mac. Serves cached entries without blocking the main
    /// actor and resolves uncached symlinks asynchronously in the background.
    func resolved(_ folder: AskFolder) -> AskFolder {
        guard folder.hostID == nil, let path = folder.path else { return folder }
        if folderAvailability[path] == nil { scheduleFolderRefresh(for: [path]) }
        return resolvedPaths[path].map { AskFolder(path: $0) } ?? folder
    }

    /// Canonical resolution used for authorization (`dial(of:)`) and settings writes (`keep(_:for:)`) so symlinked
    /// folders never bypass restrictive permissions or persist under an alias path.
    private func resolvedCanonical(_ folder: AskFolder) -> AskFolder {
        guard folder.hostID == nil, let path = folder.path else { return folder }
        if let known = resolvedPaths[path] { return AskFolder(path: known) }
        let whole = URL(filePath: path).resolvingSymlinksInPath().path
        resolvedPaths[path] = whole
        return AskFolder(path: whole)
    }

    /// What `folder`'s Mac says of it, and what the person chose for it.
    func entry(of folder: AskFolder) -> ChatFolder {
        guard let path = resolved(folder).path else { return ChatFolder(path: "") }
        let known = folder.hostID.map { mac in macModels[mac]?.entries?.first { $0.path == path } } ?? folders[path]
        return known ?? ChatFolder(path: path)
    }

    func name(of folder: AskFolder) -> String { entry(of: folder).settings.name ?? resolved(folder).name }

    /// `folder` with its Mac, where there is another device it could be on.
    func label(of folder: AskFolder) -> String {
        let hosts = hosts
        let mac = hosts.first { $0.id == folder.hostID && (hosts.count > 1 || !$0.isLocal) }
        return [name(of: folder), mac?.name].compactMap(\.self).joined(separator: " · ")
    }

    /// Reads again what this Mac's own folders say of themselves off the main actor.
    func readFolders() async {
        guard readFolder != nil else { return }
        let rawPaths = Set(threads.filter { $0.hostDeviceID == nil }.compactMap(\.workspacePath))
        let (resolved, available) = await AskThreadArchive.resolveFolders(Array(rawPaths))
        resolvedPaths = resolved
        folderAvailability = available
        await readFolderFacts(at: Set(resolved.values))
    }

    /// A chat can start in a new checkout before the folder list is shown.
    func readFolderFacts(at paths: Set<String>) async {
        guard let readFolder else { return }
        for path in paths where folderAvailability[path] == true {
            var read = await readFolder(path)
            read.settings = folders[path]?.settings ?? ChatFolderSettings()
            if folders[path] != read { folders[path] = read }
        }
    }

    /// How far agents go on their own in chat `id`: what the person chose for its folder, or else for this Mac. A folder
    /// an agent chose, or a delegated child thread, never lets it go further than its parent or ceiling could.
    func dial(of id: UUID) -> TrustDialMode {
        thread(id).map(dial(of:)) ?? trust.dial
    }

    func dial(of chat: BrowserAskThread) -> TrustDialMode {
        let folder = chat.hostDeviceID == nil ? chat.workspacePath.map { resolvedCanonical(AskFolder(path: $0)) } : nil
        return chat.dial(own: folder?.path.flatMap { folders[$0]?.settings.dial }, general: trust.dial)
    }

    /// How far agents go in `chat`, saved or not, for showing: as its own Mac last said. Nil until that Mac has.
    func shownDial(of chat: BrowserAskThread) -> TrustDialMode? {
        let (own, general) = shownDials(in: AskFolder(hostID: chat.hostDeviceID, path: chat.workspacePath))
        return (general ?? own).map { chat.dial(own: own, general: $0) }
    }

    /// The same for a new chat in `folder`.
    func shownDial(in folder: AskFolder) -> TrustDialMode? {
        let (own, general) = shownDials(in: folder)
        return own ?? general
    }

    private func shownDials(in folder: AskFolder) -> (own: TrustDialMode?, general: TrustDialMode?) {
        (
            entry(of: folder).settings.dial,
            folder.hostID == nil ? trust.dial : settingsSnapshot(for: folder.hostID)?.permissions?.dial
        )
    }

    /// Keeps `settings` for this Mac's folder `path`: only what differs from any other folder's.
    func keep(_ settings: ChatFolderSettings, for path: String) {
        let path = resolvedCanonical(AskFolder(path: path)).path ?? path
        let changesDial = folders[path]?.settings.dial != settings.dial
        folders[path, default: ChatFolder(path: path)].settings = settings
        if changesDial { stopFreeAgents() }
        folderArchive.write(folders.compactMapValues { $0.settings == ChatFolderSettings() ? nil : $0.settings })
    }

    /// Has `folder`'s own Mac keep `settings`. False when it couldn't be told.
    func change(_ settings: ChatFolderSettings, of folder: AskFolder) async -> Bool {
        guard let path = folder.path else { return false }
        guard let mac = folder.hostID else {
            keep(settings, for: path)
            return true
        }
        let generation = macGenerations[mac, default: 0]
        let wasPaired = deviceLink.pairedMacs.contains { $0.id == mac }
        guard folderSessionRemainsCurrent(mac, generation: generation, wasPaired: wasPaired),
            await remote.changeFolder(path, settings, on: mac),
            folderSessionRemainsCurrent(mac, generation: generation, wasPaired: wasPaired)
        else { return false }
        var entry = entry(of: folder)
        entry.settings = settings
        macModels[mac, default: .init()].entries = (macModels[mac]?.entries ?? []).filter { $0.path != path } + [entry]
        saveMacModelsSoon()
        return true
    }
}

// MARK: - Groups

/// The chats of one folder, which may be on several Macs, or of none.
struct AskFolderGroup: Identifiable {
    /// Where the group's next chat starts: the folder used last. Nil for chats in no folder.
    let folder: AskFolder?
    let id: String
    var chats: [BrowserAskThread]
    /// Whether its chats work in more than one checkout, which each then names.
    var isSplit = false
}

extension AskSessionStore {
    /// What tells `chat`'s group from others: its repository, or else its folder and Mac. Empty for none, and for a
    /// folder the person took off the list.
    func folderKey(of chat: BrowserAskThread) -> String {
        folderKey(of: AskFolder(hostID: chat.hostDeviceID, path: chat.workspacePath))
    }

    func folderKey(of folder: AskFolder) -> String {
        let folder = resolved(folder)
        guard let path = folder.path else { return "" }
        let entry = entry(of: folder)
        if entry.settings.isRemoved == true { return "" }
        return entry.repository ?? "\(folder.hostID?.uuidString ?? "")|\(path)"
    }

    /// `chats` by folder, each group where its first chat was, and those in no folder last.
    func folderGroups(of chats: [BrowserAskThread]) -> [AskFolderGroup] {
        var groups: [AskFolderGroup] = []
        for chat in chats {
            let key = folderKey(of: chat)
            if let index = groups.firstIndex(where: { $0.id == key }) {
                groups[index].chats.append(chat)
                let folder = AskFolder(hostID: chat.hostDeviceID, path: chat.workspacePath)
                if let first = groups[index].folder, resolved(folder) != resolved(first) {
                    groups[index].isSplit = true
                }
            } else {
                let folder = key.isEmpty ? nil : AskFolder(hostID: chat.hostDeviceID, path: chat.workspacePath)
                groups.append(AskFolderGroup(folder: folder, id: key, chats: [chat]))
            }
        }
        return groups.filter { $0.folder != nil } + groups.filter { $0.folder == nil }
    }

    /// The folders of Space `spaceID`'s chats, when there is more than one to tell apart.
    func folderChoices(in spaceID: UUID?) -> [AskFolderGroup] {
        let groups = folderGroups(
            of: visibleThreads.filter { $0.isListedChat && self.spaceID(of: $0) == spaceID && $0.hasTurns })
        return groups.count { $0.folder != nil } > 1 ? groups : []
    }
}

extension BrowserAskThread {
    /// How far its agents go where its folder says `own` and its Mac says `general`.
    fileprivate func dial(own: TrustDialMode?, general: TrustDialMode) -> TrustDialMode {
        let base = own.map { isFolderAgents ? .strictest($0, general) : $0 } ?? general
        return delegatedTrustCeiling.map { .strictest(base, $0) } ?? base
    }
}

import Foundation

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
        let own = threads.filter { isVisible($0) && (!$0.turns.isEmpty || $0.remoteSessionID != nil) }.map {
            (folder: AskFolder(hostID: $0.hostDeviceID, path: $0.workspacePath), usedAt: $0.updatedAt)
        }
        let told = macModels.flatMap { mac, models in
            (models.folders ?? [:]).map { (folder: AskFolder(hostID: mac, path: $0.key), usedAt: $0.value) }
        }
        var seen = Set<AskFolder>()
        return (own + told).sorted { $0.usedAt > $1.usedAt }.map(\.folder).filter { folder in
            guard let path = folder.path, macs.contains(folder.hostID), seen.insert(folder).inserted else {
                return false
            }
            return folder.hostID != nil || Self.isFolder(path)
        }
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
        guard let chats = try? await remote.chats(on: mac).chats else { return }
        macModels[mac, default: .init()].folders = Dictionary(
            chats.compactMap { chat in chat.thread.workspacePath.map { ($0, chat.thread.updatedAt) } },
            uniquingKeysWith: max)
        saveMacModels()
    }

    /// Has chat `id` work in `folder`, on that folder's Mac. A running chat stays on its Mac.
    func setFolder(_ folder: AskFolder, for id: UUID) {
        if thread(id)?.hostDeviceID != folder.hostID { setHost(folder.hostID, for: id) }
        guard thread(id)?.hostDeviceID == folder.hostID else { return }
        setWorkspace(folder.path, for: id)
    }
}

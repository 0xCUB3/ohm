import Foundation
import Observation

/// In-memory pending folder, host, and model selection for an unsaved new chat in a Space.
/// Shared across drawer, Peek, and full tab for the same `AskSessionStore` so moving an unsent
/// draft between surfaces keeps its exact destination, folder, and model without persisting a blank chat.
@Observable
@MainActor
final class OrbitAskDraftState {
    // MARK: - Types

    struct Pending: Equatable {
        var folder: AskFolder?
        var hasClearedFolder = false
        var providerID: String?
        var modelID: String?
        var effortID: String?
    }

    private struct StashKey: Hashable {
        let spaceID: UUID?
        let folder: AskFolder?
    }

    // MARK: - Static Variables

    private static let instances = NSMapTable<AskSessionStore, OrbitAskDraftState>.weakToStrongObjects()

    static func shared(for ask: AskSessionStore) -> OrbitAskDraftState {
        if let existing = instances.object(forKey: ask) { return existing }
        let created = OrbitAskDraftState()
        instances.setObject(created, forKey: ask)
        return created
    }

    // MARK: - Variables

    private var pendingBySpace: [UUID?: Pending] = [:]
    private var stashedComposers: [StashKey: AskComposer] = [:]
    /// Increments whenever the unsaved draft destination changes so editors commit IME marked text cleanly.
    private(set) var revision = 0

    // MARK: - Actions - Reading

    func pending(in spaceID: UUID?) -> Pending? { pendingBySpace[spaceID] }

    func folder(in spaceID: UUID?, defaultPath: String?) -> AskFolder {
        guard let pending = pendingBySpace[spaceID] else {
            return AskFolder(path: defaultPath)
        }
        if pending.hasClearedFolder {
            return AskFolder(hostID: pending.folder?.hostID)
        }
        return pending.folder ?? AskFolder(path: defaultPath)
    }

    func host(in spaceID: UUID?, ask: AskSessionStore) -> BrowserAskHost? {
        guard let hostID = pendingBySpace[spaceID]?.folder?.hostID else {
            return ask.hosts.first
        }
        return ask.hosts.first { $0.id == hostID } ?? ask.hosts.first
    }

    func selection(
        in spaceID: UUID?, fallbackFolder: AskFolder, ask: AskSessionStore
    ) -> (providerID: String?, modelID: String?, effortID: String?) {
        let base = ask.defaultSelection(for: fallbackFolder)
        guard let pending = pendingBySpace[spaceID], let providerID = pending.providerID else {
            return base
        }
        return (providerID, pending.modelID ?? base.modelID, pending.effortID ?? base.effortID)
    }

    // MARK: - Mutators

    func prepareNew(in spaceID: UUID?, folder: AskFolder?, ask: AskSessionStore) {
        let currentPending = pendingBySpace[spaceID]
        let currentFolder = currentPending?.folder
        let destinationChanged =
            folder != nil
            ? (currentFolder != folder || currentPending?.hasClearedFolder != (folder?.path == nil))
            : currentPending != nil
        if destinationChanged {
            if let existing = ask.composers[spaceID], !existing.isEmpty {
                stashedComposers[StashKey(spaceID: spaceID, folder: currentFolder)] = existing
            }
            if let restored = stashedComposers.removeValue(forKey: StashKey(spaceID: spaceID, folder: folder)) {
                ask.composers[spaceID] = restored
            } else {
                ask.composers[spaceID] = nil
            }
            revision &+= 1
        }
        if let folder {
            pendingBySpace[spaceID] = Pending(folder: folder, hasClearedFolder: folder.path == nil)
        } else {
            pendingBySpace[spaceID] = nil
        }
    }

    func setFolder(_ folder: AskFolder, in spaceID: UUID?, ask: AskSessionStore) {
        var entry = pendingBySpace[spaceID] ?? Pending()
        if entry.folder?.hostID != folder.hostID {
            entry.providerID = nil
            entry.modelID = nil
            entry.effortID = nil
        }
        entry.folder = folder
        entry.hasClearedFolder = folder.path == nil
        let settings = ask.entry(of: folder).settings
        if let providerID = settings.providerID {
            entry.providerID = providerID
            entry.modelID = settings.modelID
            entry.effortID = settings.effortID
        }
        pendingBySpace[spaceID] = entry
    }

    func setModel(
        providerID: String, modelID: String, effortID: String?, in spaceID: UUID?, ask: AskSessionStore
    ) {
        var entry = pendingBySpace[spaceID] ?? Pending()
        entry.providerID = providerID
        entry.modelID = modelID
        entry.effortID = effortID
        pendingBySpace[spaceID] = entry
        let targetHostID = entry.folder?.hostID
        if let effortID,
            let model = ask.provider(providerID, for: targetHostID)?.models.first(where: { $0.id == modelID }),
            model.efforts.contains(where: { $0.id == effortID })
        {
            ask.rememberEffort(effortID, for: model.id, of: providerID, on: targetHostID)
        }
    }

    func take(for spaceID: UUID?) -> Pending? {
        let taken = pendingBySpace.removeValue(forKey: spaceID)
        stashedComposers = stashedComposers.filter { $0.key.spaceID != spaceID || $0.key.folder != taken?.folder }
        revision &+= 1
        return taken
    }

    func clear(for spaceID: UUID?) {
        pendingBySpace.removeValue(forKey: spaceID)
        revision &+= 1
    }
}

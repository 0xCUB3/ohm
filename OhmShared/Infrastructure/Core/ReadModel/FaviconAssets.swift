import Foundation
import Observation

/// The images tabs wear, by tab. The bytes are native assets the core never
/// sees: it records only which tab wears which image. The issuer of a command
/// offers the images it holds, and each session change places, keeps, copies
/// or drops them by the rules its record documents. Each tab's image is
/// observed on its own, so a new favicon redraws only its tab, and each is
/// stored before it is announced; see `BrowserStoreFirstObservable`.
@MainActor
@Observable
final class FaviconAssets {
    // MARK: - Static Variables

    /// Whose the icons of pages that haven't opened are, which no Space's data clears.
    private static let unopened = UUID()
    private static let batchSize = 32

    // MARK: - Types

    /// A read belongs to one placement. Removing and reinserting the same
    /// ID never lets an old read replace the new tab's image.
    final class Restoration: Sendable {
        // MARK: - Variables

        let assignment: BrowserTabRuntimeAssignment
        let sourceID: UUID
        let includesSaved: Bool

        // MARK: - Initializers

        @MainActor
        init(tab: TabStateModel, in space: BrowserSpaceRuntimeAssignment, sourceID: UUID?) {
            assignment = BrowserTabRuntimeAssignment(tabID: tab.id, in: space)
            self.sourceID = sourceID ?? tab.id
            includesSaved = tab.savedURL != nil || sourceID != nil
        }
    }

    struct Restored: Sendable {
        let request: Restoration
        let image: Image?
        let saved: BrowserSavedFavicon?
    }

    /// The images the issuer of a command holds: `assigned` for the tab the
    /// core tells to adopt the image its page reported, `placed`, by tab, for
    /// the tabs the command places that had none, and `imported`, by the
    /// position of each Space an import brings, the images of that Space's
    /// tabs, open or archived.
    struct Offer {
        var assigned: Data?
        var placed: [UUID: Data] = [:]
        var imported: [[UUID: Data]] = []
    }

    /// An image a tab wears, with the fingerprint of its bytes, taken once
    /// when the image is set so a view compares images without reading them.
    struct Image: Equatable, Sendable {
        // MARK: - Variables

        let data: Data
        let identity: BrowserFaviconPayloadIdentity

        // MARK: - Initializers

        init(_ data: Data) {
            self.init(data: data, identity: BrowserFaviconPayloadIdentity(hashing: data))
        }

        /// An image whose fingerprint was already taken.
        init(data: Data, identity: BrowserFaviconPayloadIdentity) {
            self.data = data
            self.identity = identity
        }

        // MARK: - Actions - Comparison

        static func == (lhs: Image, rhs: Image) -> Bool {
            lhs.identity == rhs.identity
        }
    }

    /// One tab's image, observed on its own.
    @MainActor
    @Observable
    fileprivate final class Slot: BrowserStoreFirstObservable {
        // MARK: - Variables

        var image: Image? {
            get { observed(\.imageStorage, as: \.image) }
            set { publish(newValue, into: \.imageStorage, as: \.image) }
        }
        @ObservationIgnored private var imageStorage: Image?

        var data: Data? { image?.data }

        // MARK: - Initializers

        init(data: Data?) {
            imageStorage = data.map(Image.init)
        }
    }

    // MARK: - Variables

    @ObservationIgnored private var slots: [UUID: Slot] = [:]
    /// A missing image is unknown until its read completes. These tabs still
    /// count as kept for pruning, but have no bytes to reconcile yet.
    @ObservationIgnored private var unloaded: [UUID: Restoration] = [:]
    @ObservationIgnored private weak var restoringWorkspace: WorkspaceModel?
    @ObservationIgnored private var source: (any BrowserFaviconStoring)?
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var repairSources: Set<UUID> = []
    /// The image each saved or pinned tab keeps for the page at its saved
    /// address, which it wears again when it returns there. Read only then,
    /// so nothing observes it.
    @ObservationIgnored private var savedImages: [UUID: BrowserSavedFavicon] = [:]
    /// Tabs whose saved page's image changed since `keeper` last took it.
    @ObservationIgnored private var savedChanges: Set<UUID> = []
    /// The offer of the command whose changes are being applied, by workspace.
    @ObservationIgnored private var offers: [UUID: Offer] = [:]
    /// Tabs a change of the batch being applied removed, whose images stay
    /// for a later change that places them again.
    @ObservationIgnored private var detached: Set<UUID> = []
    /// Counts the tabs that gained an image without a slot of their own, so
    /// the readers of a tab the read model does not hold yet hear when it
    /// gains one. Every tab a change places gets a slot, even an empty one,
    /// so a tab the read model holds is observed through its slot alone and
    /// an image another tab gains never redraws it.
    private var additions: Int {
        get { observed(\.additionsStorage, as: \.additions) }
        set { publish(newValue, into: \.additionsStorage, as: \.additions) }
    }
    @ObservationIgnored private var additionsStorage = 0
    /// Hands over the image a page reported, which leaves the store that kept
    /// it until a tab adopted it.
    @ObservationIgnored var takePageImage: (UUID) -> Data? = { _ in nil }
    /// Whether a tab's icon may be asked for outside its page. A private tab's never is, as what comes back would outlive
    /// its session.
    @ObservationIgnored var mayFetchIcon: (UUID) -> Bool = { _ in false }
    /// Where the images of the one workspace whose session the core keeps in
    /// its file are kept beside that file, or nil for a core that keeps
    /// nothing.
    @ObservationIgnored private var keeper: (workspaceID: UUID, store: any BrowserFaviconStoring)?
    /// The open tabs of the kept workspace whose images `keeper` last took,
    /// each with the fingerprint of the image it wore then, or none.
    @ObservationIgnored private var kept: [UUID: BrowserFaviconPayloadIdentity?] = [:]

    /// Tabs whose membership or image may have changed since the last save.
    @ObservationIgnored private var pending: Set<UUID> = []

    // MARK: - Initializers

    deinit { loading?.cancel() }

    // MARK: - Actions - Restoration

    func restore(
        _ workspace: WorkspaceModel, from store: any BrowserFaviconStoring, copies: [TabCopied], in state: CoreState
    ) {
        guard restoringWorkspace !== workspace else { return }
        loading?.cancel()
        restoringWorkspace = workspace
        source = store
        unloaded.removeAll()
        let origins = Dictionary(uniqueKeysWithValues: copies.map { ($0.copyTabID, $0.sourceTabID) })
        repairSources = Set(origins.values)
        var requests: [Restoration] = []
        for space in workspace.spaces.models {
            let assignment = BrowserSpaceRuntimeAssignment(space: space)
            for tab in space.tabs.models where slots[tab.id]?.data == nil {
                let request = Restoration(tab: tab, in: assignment, sourceID: origins[tab.id])
                unloaded[tab.id] = request
                requests.append(request)
            }
        }
        // Windows open after the workspace, before this main-actor turn ends.
        loading = Task(priority: .utility) { [weak self, weak state, weak workspace, requests] in
            guard let workspace, state?.workspaces[workspace.id] === workspace, let windows = state?.windows else {
                return
            }
            var visible: Set<UUID> = []
            for window in windows.values where window.workspaceID == workspace.id {
                if let tabID = window.shownTabID(in: window.shownSpaceID) { visible.insert(tabID) }
                if let cards = window.cards(in: window.shownSpaceID) { visible.formUnion(cards.tabIDs) }
            }
            var ordered = requests
            let background = ordered.partition { !visible.contains($0.assignment.tabID) }
            for var remaining in [ordered[..<background], ordered[background...]] {
                while !remaining.isEmpty {
                    guard !Task.isCancelled, state?.workspaces[workspace.id] === workspace else { return }
                    let batch = remaining.prefix(Self.batchSize)
                    remaining = remaining.dropFirst(batch.count)
                    let needed = batch.filter { self?.unloaded[$0.assignment.tabID] === $0 }
                    for result in await store.readFavicons(needed) { self?.apply(result) }
                }
            }
            guard let self, !Task.isCancelled else { return }
            source = nil
            repairSources.removeAll()
            if keeper?.workspaceID == workspace.id { store.pruneFavicons(keeping: Set(kept.keys)) }
        }
    }

    /// Only an explicit request for the bytes (a resident page, a copy or a
    /// saved-page edit) needs to finish one read ahead of the background task.
    private func resolve(_ tabID: UUID) {
        guard let request = unloaded[tabID], let source else { return }
        apply(source.readFavicon(request))
    }

    private func apply(_ result: Restored) {
        let assignment = result.request.assignment
        let tabID = assignment.tabID
        guard unloaded[tabID] === result.request else { return }
        unloaded[tabID] = nil
        guard let workspace = restoringWorkspace, let slot = slots[tabID] else { return }
        // The tab may have moved within its profile while the disk read ran.
        let original = workspace.spaces.model(assignment.spaceID)
        let owner =
            original?.holds(tabID: tabID) == true
            ? original : workspace.spaces.models.first { $0.holds(tabID: tabID) }
        guard owner?.profileID == assignment.profileID else { return }
        let repaired = result.request.sourceID != tabID
        if kept.index(forKey: tabID) != nil {
            kept.updateValue(result.image?.identity, forKey: tabID)
            if repaired { keeper?.store.reconcile(result.image?.data, tabID: tabID) }
        }
        if let saved = result.saved {
            savedImages[tabID] = saved
            if repaired {
                if kept.index(forKey: tabID) != nil {
                    keeper?.store.keepSavedFavicon(saved, tabID: tabID)
                } else {
                    savedChanges.insert(tabID)
                }
            }
        }
        slot.image = result.image
    }

    // MARK: - Actions - Reading

    /// The image the tab wears, or nil when it wears none.
    func image(of tabID: UUID) -> Data? {
        resolve(tabID)
        return icon(of: tabID)?.data
    }

    /// The image the tab wears with its fingerprint, or nil when it wears
    /// none. Reading it observes only the tab's own slot.
    func icon(of tabID: UUID) -> Image? {
        guard let slot = slots[tabID] else {
            _ = additions
            return nil
        }
        return slot.image
    }

    // MARK: - Actions - Fetching

    /// Gives a tab that wears none the icon its site keeps at the usual address, for a page that hasn't opened here, such
    /// as one an agent pinned or another device sent.
    func fetchIcon(of tabID: UUID, at page: URL) async {
        guard mayFetchIcon(tabID), let slot = slots[tabID], slot.data == nil else { return }
        if let request = unloaded[tabID], let source {
            guard let result = await source.readFavicons([request]).first else { return }
            apply(result)
        }
        guard slots[tabID] === slot, slot.data == nil,
            let data = await BrowserFaviconFallbackLoader.shared.data(for: page, profileID: Self.unopened),
            slots[tabID] === slot, slot.data == nil
        else { return }
        setImage(data, of: tabID)
    }

    // MARK: - Actions - Keeping

    /// Keeps the images of `workspace`'s open tabs in `store` from now on,
    /// following each batch that changes its session. The images of every
    /// tab it does not hold open go from the store at once.
    func keep(_ workspace: WorkspaceModel, in store: any BrowserFaviconStoring) {
        keeper = (workspace.id, store)
        kept = [:]
        pending = Set(workspace.spaces.models.lazy.flatMap { $0.tabs.models.lazy.map(\.id) })
        keepImages(of: workspace, pruning: true)
    }

    /// Reconcile only tabs touched since the last batch. Check membership
    /// after every move, archive and restore in the batch has landed.
    func keepImages(of workspace: WorkspaceModel, pruning: Bool = false) {
        guard let keeper, keeper.workspaceID == workspace.id else { return }
        // Keep the launch directory sweep behind the visible reads. A later
        // deletion still prunes immediately, retaining any repair sources.
        var prune = pruning && source == nil
        for tabID in pending {
            guard pruning || workspace.holdsOpen(tabID: tabID) else {
                if kept.removeValue(forKey: tabID) != nil { prune = true }
                continue
            }
            if unloaded[tabID] != nil {
                kept.updateValue(nil, forKey: tabID)
                continue
            }
            let icon = slots[tabID]?.image
            let previous = kept.updateValue(icon?.identity, forKey: tabID)
            if let previous, previous == icon?.identity { continue }
            if icon == nil, let previous, previous != nil {
                keeper.store.forgetFavicon(tabID: tabID)
            } else {
                keeper.store.reconcile(icon?.data, tabID: tabID)
            }
        }
        pending.removeAll()
        for tabID in savedChanges where kept.index(forKey: tabID) != nil {
            keeper.store.keepSavedFavicon(savedImages[tabID], tabID: tabID)
        }
        savedChanges.removeAll()
        if prune { keeper.store.pruneFavicons(keeping: Set(kept.keys).union(repairSources)) }
    }

    // MARK: - Actions - Offers

    /// Holds the images the issuer of a command in `workspaceID` offers until
    /// it withdraws them, once the core's changes for the command are applied.
    func offer(_ offer: Offer, in workspaceID: UUID) {
        offers[workspaceID] = offer
    }

    func withdrawOffer(in workspaceID: UUID) {
        offers[workspaceID] = nil
    }

    // MARK: - Actions - Changes

    /// Tabs a change placed where they were not before: each keeps the image
    /// it wore, even one a change earlier in the batch removed, and a tab that
    /// wore none takes the one the issuer offered, or an empty slot.
    func place(_ tabIDs: some Sequence<UUID>, in workspaceID: UUID) {
        let offer = offers[workspaceID]
        for tabID in tabIDs {
            detached.remove(tabID)
            if keeper?.workspaceID == workspaceID { pending.insert(tabID) }
            guard slots[tabID]?.data == nil else { continue }
            if slots[tabID] == nil || offer?.placed[tabID] != nil {
                setImage(offer?.placed[tabID], of: tabID)
            }
        }
    }

    /// Images the platform kept before its session reached the read model,
    /// such as the ones a launch reads from disk: each tab `holds` names that
    /// wears none takes its own.
    func adopt(_ images: [UUID: Data], holding holds: (UUID) -> Bool) {
        for (tabID, data) in images where slots[tabID]?.data == nil && holds(tabID) {
            setImage(data, of: tabID)
        }
    }

    /// The saved pages' images the platform kept before its session reached
    /// the read model, as a launch reads them from disk: each tab `holds`
    /// names that keeps none takes its own. A tab in `unkept`, such as one a
    /// repair gave a new identity, has none of its own on disk yet, so the
    /// store takes it on the next keeping.
    func adoptSaved(
        _ images: [UUID: BrowserSavedFavicon], unkept: Set<UUID> = [], holding holds: (UUID) -> Bool
    ) {
        for (tabID, image) in images where savedImages[tabID] == nil && holds(tabID) {
            savedImages[tabID] = image
            if unkept.contains(tabID) { savedChanges.insert(tabID) }
        }
    }

    /// The tab's saved page is the one whose favicon address is `address`,
    /// and the image it wears now is that page's; without an address or an
    /// image it keeps none.
    func keepSavedImage(of tabID: UUID, for address: String?) {
        resolve(tabID)
        let image = address.flatMap { address in
            slots[tabID]?.data.map { BrowserSavedFavicon(address: address, data: $0) }
        }
        guard savedImages[tabID] != image else { return }
        savedImages[tabID] = image
        savedChanges.insert(tabID)
    }

    /// The tab returned to its saved address: it wears the image kept for the
    /// page whose favicon address is `address`, or none, and never the image
    /// of the page it left.
    func wearSavedImage(of tabID: UUID, for address: String?) {
        resolve(tabID)
        setImage(savedImages[tabID].flatMap { $0.address == address ? $0.data : nil }, of: tabID)
    }

    /// Tabs a change removed keep their images until the batch ends.
    func detach(_ tabIDs: some Sequence<UUID>) {
        for tabID in tabIDs {
            detached.insert(tabID)
            if kept.index(forKey: tabID) != nil { pending.insert(tabID) }
        }
    }

    /// A copy shows the image its source wears, or the one offered for it.
    func copy(_ sourceTabID: UUID, to copyTabID: UUID, in workspaceID: UUID) {
        setImage(image(of: sourceTabID) ?? offers[workspaceID]?.placed[sourceTabID], of: copyTabID)
    }

    /// Each tab an import placed wears the image its issuer offered for the
    /// tab it came from. Every image is read before any is set.
    func place(imported tabs: [ImportedTab], in workspaceID: UUID) {
        let offered = offers[workspaceID]?.imported ?? []
        let images = tabs.map { tab in
            (tab.tabID, offered.indices.contains(tab.source) ? offered[tab.source][tab.sourceTabID] : nil)
        }
        for (tabID, image) in images {
            detached.remove(tabID)
            setImage(image, of: tabID)
        }
    }

    /// A tab told to adopt an image wears the one `pageID` reported, which
    /// moves here from the page's store, or with no page the one its command's
    /// issuer offered, and keeps its own when neither holds one; one told not
    /// to adopt wears none.
    func assign(adopts: Bool, to tabID: UUID, in workspaceID: UUID, from pageID: UUID?) {
        guard adopts else {
            setImage(nil, of: tabID)
            return
        }
        let offered = if let pageID { takePageImage(pageID) } else { offers[workspaceID]?.assigned }
        if let offered { setImage(offered, of: tabID) }
    }

    /// The batch ended: a removed tab that `holds` says no workspace holds
    /// any longer loses its image.
    func finishBatch(holding holds: (UUID) -> Bool) {
        for tabID in detached where !holds(tabID) {
            unloaded[tabID] = nil
            slots.removeValue(forKey: tabID)?.image = nil
            savedImages[tabID] = nil
        }
        detached.removeAll()
    }

    // MARK: - Mutators

    private func setImage(_ data: Data?, of tabID: UUID) {
        resolve(tabID)
        if let slot = slots[tabID] {
            guard slot.data != data else { return }
            if kept.index(forKey: tabID) != nil { pending.insert(tabID) }
            slot.image = data.map(Image.init)
        } else {
            if kept.index(forKey: tabID) != nil { pending.insert(tabID) }
            slots[tabID] = Slot(data: data)
            if data != nil { additions &+= 1 }
        }
    }
}

extension FaviconAssets: BrowserStoreFirstObservable {}

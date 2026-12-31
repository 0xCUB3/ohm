import Foundation
import WebKit

/// WebKit leaves some entries out of its UI-facing lists and its
/// `canGoBack`/`canGoForward` while keeping them in the session: Navigation API
/// entries even after an allowed link click, and any entry a script created
/// without user activation once the page moves off it. Keep the actual WebKit
/// items we observed, so traversal preserves document state and does not
/// reload their URLs.
///
/// - Back still uses WebKit's filter for script-created entries without a link
///   activation, which keeps a page from trapping the person behind entries it
///   added on its own.
/// - Forward offers every entry ahead of the current one that the page has
///   shown, so the page the person just left by going back stays reachable.
@MainActor
struct BrowserPageNavigationHistory {
    // MARK: - Static Variables

    /// WebKit's own back-forward list capacity (`WebBackForwardList`'s
    /// `DefaultCapacity`). WebKit drops its oldest entry past it when a page
    /// commits, and its swipe gestures walk that list directly, so the
    /// supplement never keeps more than WebKit does.
    static let capacity = 100

    // MARK: - Variables

    private var entries: [WKBackForwardListItem] = []
    private var indexByObjectID: [ObjectIdentifier: Int] = [:]
    private var itemByID: [UUID: WKBackForwardListItem] = [:]
    private var linkItems: Set<ObjectIdentifier> = []
    /// Entries that became current since the last document commit. A commit
    /// onto one of them is a new document rather than a return to history.
    private var arrivals: Set<ObjectIdentifier> = []
    private var currentIndex = 0
    private var pendingLinkURL: URL?
    private var pendingLinkSource: ObjectIdentifier?
    /// The request that opens an address for Ohm, until its page commits or
    /// fails.
    private var openingRequest: URLRequest?
    private(set) var backItems: [WKBackForwardListItem] = []
    private(set) var forwardItems: [WKBackForwardListItem] = []
    /// The identity each entry kept takes in the core, made when the entry
    /// is first seen. WebKit cannot carry it in the item itself, so it lasts
    /// as long as the entry does here.
    private var entryIDs: [ObjectIdentifier: UUID] = [:]
    /// The identity the next new entry takes: the core's, for an entry it
    /// asked the page to load again.
    private var nextEntryID: UUID?

    /// The page's history as the core keeps it: the entries Back and Forward
    /// reach and the current one, oldest first, and the index of the current
    /// one; nil before anything committed.
    var reported: (entries: [PageHistoryEntry], current: Int)? {
        guard entries.indices.contains(currentIndex) else { return nil }
        let listed = backItems + [entries[currentIndex]] + forwardItems
        return (listed.compactMap(entry), backItems.count)
    }

    // MARK: - Actions - Navigation

    /// The item for the entry `entryID` names, when the page still keeps it.
    func item(_ entryID: UUID) -> WKBackForwardListItem? {
        itemByID[entryID]
    }

    /// The next entry the page commits takes `entryID`.
    mutating func expectEntry(_ entryID: UUID?) {
        nextEntryID = entryID
    }

    /// A new entry takes the identity the core's load expected, if any.
    private mutating func takeExpectedEntry(_ item: WKBackForwardListItem) {
        guard let expected = nextEntryID else { return }
        entryIDs[ObjectIdentifier(item)] = expected
        nextEntryID = nil
    }

    private func entry(_ item: WKBackForwardListItem) -> PageHistoryEntry? {
        guard let id = entryIDs[ObjectIdentifier(item)] else { return nil }
        return PageHistoryEntry(id: id, url: item.url.absoluteString, title: item.title ?? "")
    }

    private mutating func rebuildObjectIndex() {
        indexByObjectID.removeAll(keepingCapacity: true)
        for (index, item) in entries.enumerated() {
            indexByObjectID[ObjectIdentifier(item)] = index
        }
    }

    private mutating func rebuildIdentities() {
        let retained = Set(indexByObjectID.keys)
        linkItems.formIntersection(retained)
        arrivals.formIntersection(retained)
        entryIDs = entryIDs.filter { retained.contains($0.key) }
        itemByID.removeAll(keepingCapacity: true)
        for item in entries {
            let objectID = ObjectIdentifier(item)
            let id = entryIDs[objectID] ?? UUID()
            entryIDs[objectID] = id
            itemByID[id] = item
        }
    }

    mutating func recordLink(to url: URL?, in list: WKBackForwardList) {
        synchronize(with: list)
        if let current = list.currentItem {
            linkItems.insert(ObjectIdentifier(current))
        }
        pendingLinkSource = list.currentItem.map(ObjectIdentifier.init)
        pendingLinkURL = url
    }

    mutating func redirectLink(to url: URL?) {
        guard pendingLinkURL != nil, let url else { return }
        pendingLinkURL = url
    }

    mutating func clearPendingLink() {
        pendingLinkURL = nil
        pendingLinkSource = nil
        openingRequest = nil
    }

    /// Keeps `request` when it opens `address`, the one Ohm asked for. WebKit
    /// may spell it another way, such as with a slash at its end.
    mutating func recordOpening(_ request: URLRequest, of address: URL?) {
        guard request.httpMethod == "GET", let address, let url = request.url,
            Self.matchesPendingLink(url, pending: address)
        else {
            openingRequest = nil
            return
        }
        openingRequest = request
    }

    /// Gives up the request Ohm opened, so that it starts again only once.
    mutating func takeOpening() -> URLRequest? {
        defer { openingRequest = nil }
        return openingRequest
    }

    private static func matchesPendingLink(_ committed: URL, pending: URL) -> Bool {
        if committed == pending { return true }
        guard let lhs = URLComponents(url: committed, resolvingAgainstBaseURL: false),
            let rhs = URLComponents(url: pending, resolvingAgainstBaseURL: false),
            let lhsScheme = lhs.scheme?.lowercased(), let rhsScheme = rhs.scheme?.lowercased(),
            let lhsHost = lhs.host?.lowercased(), let rhsHost = rhs.host?.lowercased(),
            lhsHost == rhsHost,
            lhs.port == rhs.port,
            lhs.percentEncodedQuery == rhs.percentEncodedQuery,
            lhs.percentEncodedFragment == rhs.percentEncodedFragment
        else { return false }
        let compatibleScheme = lhsScheme == rhsScheme || (rhsScheme == "http" && lhsScheme == "https")
        guard compatibleScheme else { return false }
        let lhsPath =
            lhs.percentEncodedPath.hasSuffix("/") && lhs.percentEncodedPath.count > 1
            ? String(lhs.percentEncodedPath.dropLast()) : lhs.percentEncodedPath
        let rhsPath =
            rhs.percentEncodedPath.hasSuffix("/") && rhs.percentEncodedPath.count > 1
            ? String(rhs.percentEncodedPath.dropLast()) : rhs.percentEncodedPath
        return (lhsPath.isEmpty ? "/" : lhsPath) == (rhsPath.isEmpty ? "/" : rhsPath)
    }

    /// A document committed. A new entry replaces the document the supplements
    /// described, and WebKit may drop the entries it omits from its lists with
    /// it, so history returns to WebKit's own list while preserving `linkItems`
    /// and identities for entries WebKit still retains. Returning to an entry
    /// the page already showed keeps them, including forward entries.
    mutating func documentDidCommit(in list: WKBackForwardList) {
        synchronize(with: list)
        openingRequest = nil
        defer { arrivals = [] }
        guard let current = list.currentItem, arrivals.contains(ObjectIdentifier(current)) else { return }
        let nativeBack = list.backList
        let nativeForward = list.forwardList
        var retainedList = nativeBack + [current] + nativeForward
        if retainedList.count > Self.capacity {
            let removed = min(retainedList.count - Self.capacity, nativeBack.count)
            retainedList = Array(retainedList.dropFirst(removed).prefix(Self.capacity))
        }
        entries = retainedList
        rebuildObjectIndex()
        currentIndex = indexByObjectID[ObjectIdentifier(current)] ?? 0
        pendingLinkURL = nil
        pendingLinkSource = nil
        rebuildIdentities()
        backItems = Array(entries.prefix(currentIndex))
        forwardItems = Array(entries.dropFirst(currentIndex + 1))
    }

    mutating func synchronize(with list: WKBackForwardList) {
        guard let current = list.currentItem else { return }
        let nativeBack = list.backList
        let nativeForward = list.forwardList
        let currentObjectID = ObjectIdentifier(current)
        if entries.isEmpty {
            entries = nativeBack + [current] + nativeForward
            rebuildObjectIndex()
            arrivals.insert(currentObjectID)
            // A new page's only entry is the load the core asked for, never a
            // list WebKit restored.
            if nativeBack.isEmpty, nativeForward.isEmpty { takeExpectedEntry(current) }
        } else if indexByObjectID[currentObjectID] == nil {
            // A new entry discards the old forward branch. A restored list may
            // contain entries we have not observed yet; seed those below too.
            entries = Array(entries.prefix(currentIndex + 1)) + [current]
            rebuildObjectIndex()
            arrivals.insert(currentObjectID)
            takeExpectedEntry(current)
        }
        // Merge native entries in their own order in a single linear pass.
        var beforeAnchor: [ObjectIdentifier: [WKBackForwardListItem]] = [:]
        var afterAnchor: [ObjectIdentifier: [WKBackForwardListItem]] = [:]
        var seen = Set(indexByObjectID.keys)
        var anchor = currentObjectID
        var hasInserts = false
        for item in nativeBack.reversed() {
            let id = ObjectIdentifier(item)
            if seen.insert(id).inserted {
                beforeAnchor[anchor, default: []].append(item)
                hasInserts = true
            } else if indexByObjectID[id] != nil {
                anchor = id
            }
        }
        anchor = currentObjectID
        for item in nativeForward {
            let id = ObjectIdentifier(item)
            if seen.insert(id).inserted {
                afterAnchor[anchor, default: []].append(item)
                hasInserts = true
            } else if indexByObjectID[id] != nil {
                anchor = id
            }
        }
        if hasInserts {
            var merged: [WKBackForwardListItem] = []
            merged.reserveCapacity(seen.count)
            for item in entries {
                let id = ObjectIdentifier(item)
                if let prefix = beforeAnchor[id] { merged.append(contentsOf: prefix.reversed()) }
                merged.append(item)
                if let suffix = afterAnchor[id] { merged.append(contentsOf: suffix) }
            }
            entries = merged
            rebuildObjectIndex()
        }
        currentIndex = indexByObjectID[currentObjectID] ?? 0
        if let pendingLinkURL, pendingLinkSource != currentObjectID {
            if Self.matchesPendingLink(current.url, pending: pendingLinkURL) {
                linkItems.insert(currentObjectID)
            }
            self.pendingLinkURL = nil
            pendingLinkSource = nil
        }
        // Match WebKit's bounded session list instead of retaining old items
        // after its oldest entries have been evicted.
        if entries.count > Self.capacity {
            let removed = min(entries.count - Self.capacity, currentIndex)
            entries.removeFirst(removed)
            currentIndex -= removed
            entries = Array(entries.prefix(Self.capacity))
            rebuildObjectIndex()
        }
        rebuildIdentities()
        let allowed = linkItems.union((nativeBack + nativeForward).map(ObjectIdentifier.init))
        backItems = entries.prefix(currentIndex).filter { allowed.contains(ObjectIdentifier($0)) }
        forwardItems = Array(entries.dropFirst(currentIndex + 1))
    }
}

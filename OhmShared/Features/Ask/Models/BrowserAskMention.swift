import Foundation

/// Whether a follow-up sent while a reply is running queues behind it or steers it immediately.
enum AskFollowUpBehavior: String, CaseIterable, Identifiable, Sendable {
    case queue
    case steer

    // MARK: - Static Variables

    static let storageKey = "ohm.ask.followUpBehavior"
    static let standard: Self = .steer

    static func current(in defaults: UserDefaults = .standard) -> Self {
        defaults.string(forKey: storageKey).flatMap(Self.init(rawValue:)) ?? standard
    }

    // MARK: - Variables

    var id: Self { self }
    var alternate: Self { self == .queue ? .steer : .queue }
    var steers: Bool { self == .steer }

    var title: String {
        switch self {
        case .queue: String(localized: "Queue")
        case .steer: String(localized: "Steer")
        }
    }

    var actionTitle: String {
        switch self {
        case .queue: String(localized: "Queue follow-up")
        case .steer: String(localized: "Steer now")
        }
    }

    var symbol: String {
        switch self {
        case .queue: "text.append"
        case .steer: "arrow.turn.up.right"
        }
    }

    var placeholder: String {
        switch self {
        case .queue: String(localized: "Queue a follow-up…")
        case .steer: String(localized: "Steer this reply…")
        }
    }

    // MARK: - Actions

    func resolved(alternate isAlternate: Bool) -> Self {
        isAlternate ? alternate : self
    }
}

/// The word a prompt's caret ends when it looks for something: after an `@`, a tab to attach or a file to name, and
/// after a `/` the prompt starts with, a command of the agent's.
struct BrowserAskMention {
    // MARK: - Types

    enum Kind: Character {
        case tabOrFile = "@"
        case command = "/"
    }

    // MARK: - Variables

    let kind: Kind
    let range: Range<String.Index>
    let query: String

    // MARK: - Initializers

    /// The mention in `text` with the caret `caret` UTF-16 units in, or nil
    /// where there is none.
    init?(in text: String, caret: Int) {
        let end = String.Index(utf16Offset: caret, in: text)
        let start = text[..<end].lastIndex(where: \.isWhitespace).map(text.index(after:)) ?? text.startIndex
        guard start < end, let kind = Kind(rawValue: text[start]), kind == .tabOrFile || start == text.startIndex
        else { return nil }
        self.kind = kind
        range = start..<end
        query = String(text[text.index(after: start)..<end])
    }

    // MARK: - Actions

    /// `text` with `words` in place of the whole word the mention is in, and where the caret goes, in UTF-16 units.
    func replaced(with words: String, in text: String) -> (text: String, caret: Int) {
        let rest = text[range.upperBound...].drop { !$0.isWhitespace }
        let start = "\(text[..<range.lowerBound])\(words) "
        return (start + rest.drop { $0 == " " }, start.utf16.count)
    }
}

/// One Space's attachable web tabs, read and sorted once per change of the session so that a keystroke of an `@` mention
/// only filters them.
private struct AskTabMentionSnapshot {
    // MARK: - Types

    struct Entry {
        let id: UUID
        let title: String
        let subtitle: String?
        let lowerTitle: String
        let lowerPageTitle: String?
        let lowerHost: String
        let lowerURL: String

        func matchesFallback(lowerQuery: String, tokens: [Substring]) -> Bool {
            if let lowerPageTitle, lowerPageTitle.contains(lowerQuery) { return true }
            if lowerURL.contains(lowerQuery) { return true }
            guard tokens.count > 1 else { return false }
            return tokens.allSatisfy { token in
                lowerTitle.contains(token) || lowerHost.contains(token)
                    || lowerPageTitle?.contains(token) == true || lowerURL.contains(token)
            }
        }
    }

    // MARK: - Variables

    let spaceID: UUID
    let revision: BrowserSessionRevision
    /// Pre-sorted by `lastActivatedAt` descending so bucketed matches keep recency order without sorting.
    let entries: [Entry]

    // MARK: - Actions

    func matching(_ query: String) -> [Entry] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return entries }
        let lowerQuery = trimmed.lowercased()
        let tokens = lowerQuery.split(whereSeparator: \.isWhitespace)
        var tier0: [Entry] = []
        var tier1: [Entry] = []
        var tier2: [Entry] = []
        var tier3: [Entry] = []
        var tier4: [Entry] = []
        for entry in entries {
            if entry.lowerTitle.hasPrefix(lowerQuery) {
                tier0.append(entry)
            } else if entry.lowerHost.hasPrefix(lowerQuery) {
                tier1.append(entry)
            } else if entry.lowerTitle.contains(lowerQuery) {
                tier2.append(entry)
            } else if entry.lowerHost.contains(lowerQuery) {
                tier3.append(entry)
            } else if entry.matchesFallback(lowerQuery: lowerQuery, tokens: tokens) {
                tier4.append(entry)
            }
        }
        return tier0 + tier1 + tier2 + tier3 + tier4
    }
}

extension Sequence<OrbitPaletteNavigationItem> {
    /// The tabs among these that a prompt doesn't carry yet, in the same order.
    func tabs(notAttached attached: Set<UUID>) -> [(id: UUID, item: OrbitPaletteNavigationItem)] {
        compactMap { item in
            guard case .switchToTab(let id) = item.action, !attached.contains(id) else { return nil }
            return (id, item)
        }
    }
}

@MainActor
private final class AskTabMentionIndex {
    // MARK: - Static Variables

    private static let caches = NSMapTable<BrowserStore, AskTabMentionIndex>.weakToStrongObjects()

    static func cache(for store: BrowserStore) -> AskTabMentionIndex {
        if let existing = caches.object(forKey: store) { return existing }
        let created = AskTabMentionIndex()
        caches.setObject(created, forKey: store)
        return created
    }

    static func clear(for store: BrowserStore) {
        caches.removeObject(forKey: store)
    }

    // MARK: - Variables

    private var snapshot: AskTabMentionSnapshot?

    // MARK: - Actions

    func snapshot(for space: SpaceModel, revision: BrowserSessionRevision) -> AskTabMentionSnapshot {
        if let snapshot, snapshot.spaceID == space.id, snapshot.revision == revision {
            return snapshot
        }
        let entries = space.tabs.models
            .filter {
                $0.placement.isPersons && $0.nativeView == nil && !$0.isStartPage && $0.address?.webScheme != nil
            }
            .sorted { $0.lastActivatedAt > $1.lastActivatedAt }
            .map { tab -> AskTabMentionSnapshot.Entry in
                let host = tab.address?.host().map(OrbitPaletteNavigationItem.stripWWW)
                let title = tab.displayTitle.isEmpty ? (host ?? "Tab") : tab.displayTitle
                let lowerPageTitle = tab.displayTitle == tab.title ? nil : tab.title.lowercased()
                let lowerURL = (tab.savedURL ?? tab.address?.absoluteString ?? "").lowercased()
                return AskTabMentionSnapshot.Entry(
                    id: tab.id,
                    title: title,
                    subtitle: host,
                    lowerTitle: title.lowercased(),
                    lowerPageTitle: lowerPageTitle,
                    lowerHost: host?.lowercased() ?? "",
                    lowerURL: lowerURL
                )
            }
        let fresh = AskTabMentionSnapshot(spaceID: space.id, revision: revision, entries: entries)
        snapshot = fresh
        return fresh
    }
}

extension BrowserStore {
    // MARK: - Actions - Ask

    /// The shown Space's tabs that match `query`, most recently active first when browsing and ranked by match
    /// tier with recency tie-breaking when filtering. The tab on screen is among them, which a palette tied to the
    /// window leaves out. A private window or a locked Space has none, and forgets what it had.
    func askTabs(matching query: String, lockedSpaceIDs: Set<UUID>) -> [OrbitPaletteNavigationItem] {
        guard !isPrivateBrowsing, let space = shownSpace, !lockedSpaceIDs.contains(space.id) else {
            AskTabMentionIndex.clear(for: self)
            return []
        }
        let snapshot = AskTabMentionIndex.cache(for: self).snapshot(for: space, revision: sessionRevision)
        let favicons = core.state.favicons
        return snapshot.matching(query).map { entry in
            OrbitPaletteNavigationItem(
                id: entry.id.uuidString, title: entry.title, subtitle: entry.subtitle, symbol: "globe",
                faviconData: favicons.icon(of: entry.id)?.data, kind: .tab, action: .switchToTab(entry.id))
        }
    }
}

import Foundation

/// Whether a follow-up sent while a reply is running queues behind it or steers it immediately.
enum AskFollowUpBehavior: String, CaseIterable, Identifiable, Sendable {
    case queue
    case steer

    // MARK: - Static Variables

    static let storageKey = "ohm.ask.followUpBehavior"
    static let standard: Self = .queue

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

extension BrowserStore {
    // MARK: - Actions - Ask

    /// The shown Space's tabs that match `query`, most recently active first when browsing and ranked by match
    /// tier with recency tie-breaking when filtering. The tab on screen is among them, which a palette tied to the
    /// window leaves out.
    func askTabs(matching query: String, lockedSpaceIDs: Set<UUID>) -> [OrbitPaletteNavigationItem] {
        guard !isPrivateBrowsing, let space = shownSpace, !lockedSpaceIDs.contains(space.id) else { return [] }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return space.tabs.models
                .filter {
                    $0.placement.isPersons && $0.nativeView == nil && !$0.isStartPage && $0.address?.webScheme != nil
                }
                .sorted { $0.lastActivatedAt > $1.lastActivatedAt }
                .map { tab in
                    let host = tab.address?.host().map(OrbitPaletteNavigationItem.stripWWW)
                    let title = tab.displayTitle.isEmpty ? (host ?? "Tab") : tab.displayTitle
                    return OrbitPaletteNavigationItem(
                        id: tab.id.uuidString, title: title, subtitle: host, symbol: "globe",
                        faviconData: core.state.favicons.icon(of: tab.id)?.data,
                        kind: .tab, action: .switchToTab(tab.id))
                }
        }
        let origin = PaletteOrigin(windowID: windowID, spaceID: space.id, tabID: nil, pageID: nil, surface: .detached)
        let lastActivated = Dictionary(
            space.tabs.models.map { ($0.id, $0.lastActivatedAt) }, uniquingKeysWith: max)
        let lowerQuery = trimmed.lowercased()
        var seen = Set<UUID>()
        return [PaletteScope.tabs, .saved].flatMap { scope in
            let matches = PaletteMatches(
                origin: origin, text: query, narrowing: .paletteScopeFilter(PaletteScopeFilter(scope: scope)),
                allowsCompletion: false, pasteboard: nil, remote: nil, pageFacts: nil)
            return ((try? core.query(matches))?.groups ?? []).flatMap(\.rows)
        }
        .compactMap { OrbitPaletteNavigationItem.map($0, favicons: core.state.favicons, includeFolders: false) }
        .compactMap { item -> (item: OrbitPaletteNavigationItem, tier: Int, activatedAt: Date)? in
            guard case .switchToTab(let id) = item.action, seen.insert(id).inserted else { return nil }
            let title = item.title.lowercased()
            let host = item.subtitle?.lowercased() ?? ""
            let tier =
                if title.hasPrefix(lowerQuery) {
                    0
                } else if host.hasPrefix(lowerQuery) {
                    1
                } else if title.contains(lowerQuery) {
                    2
                } else if host.contains(lowerQuery) {
                    3
                } else {
                    4
                }
            return (item, tier, lastActivated[id] ?? .distantPast)
        }
        .sorted { $0.tier != $1.tier ? $0.tier < $1.tier : $0.activatedAt > $1.activatedAt }
        .map(\.item)
    }
}

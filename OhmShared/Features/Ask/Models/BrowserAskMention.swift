import Foundation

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

    /// The shown Space's tabs that match `query`, ranked as the command palette ranks them, open ones first. The
    /// tab on screen is among them, which a palette tied to the window leaves out.
    func askTabs(matching query: String, lockedSpaceIDs: Set<UUID>) -> [OrbitPaletteNavigationItem] {
        guard !isPrivateBrowsing, let space = shownSpace, !lockedSpaceIDs.contains(space.id) else { return [] }
        let origin = PaletteOrigin(windowID: windowID, spaceID: space.id, tabID: nil, pageID: nil, surface: .detached)
        return [PaletteScope.tabs, .saved].flatMap { scope in
            let matches = PaletteMatches(
                origin: origin, text: query, narrowing: .paletteScopeFilter(PaletteScopeFilter(scope: scope)),
                allowsCompletion: false, pasteboard: nil, remote: nil, pageFacts: nil)
            return ((try? core.query(matches))?.groups ?? []).flatMap(\.rows)
        }
        .compactMap { OrbitPaletteNavigationItem.map($0, favicons: core.state.favicons, includeFolders: false) }
    }
}

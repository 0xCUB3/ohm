import Foundation

/// Unified intent and contextual-rail model shared across the macOS Command Bar,
/// iPad Floating Command Deck, and iPhone Rising Omnibar.
public enum CommandDeckIntent: Equatable, Sendable {
    case idle
    case currentPage(host: String, title: String)
    case navigate(host: String)
    case ask(prompt: String)
    case scoped(CommandBarScope, query: String)
    case search(query: String)

    /// Compact trailing action pill label reflecting what Return does right now.
    public var actionPillTitle: String? {
        switch self {
        case .idle: return nil
        case .currentPage: return "Current Page"
        case .navigate: return "Go \u{21A9}\u{FE0E}"
        case .ask: return "Ask \u{21A9}\u{FE0E}"
        case .scoped(let scope, _): return scope.displayTitle
        case .search: return "Search \u{21A9}\u{FE0E}"
        }
    }

    /// SF Symbol for the leading intent plate when not showing a site monogram.
    public var leadingSymbolName: String {
        switch self {
        case .idle, .search: return "magnifyingglass"
        case .currentPage, .navigate: return "globe"
        case .ask: return OhmSymbol.ask
        case .scoped(let scope, _):
            switch scope {
            case .all: return "magnifyingglass"
            case .tabs: return "square.on.square"
            case .history: return "clock"
            case .commands: return "command"
            }
        }
    }

    public var isAsk: Bool {
        if case .ask = self { return true }
        return false
    }

    public var isCurrentPage: Bool {
        if case .currentPage = self { return true }
        return false
    }
}

/// One-tap contextual action shown in the Command Deck rail when opened on an active page.
public enum CommandDeckQuickAction: String, CaseIterable, Equatable, Sendable {
    case askPage
    case copyLink
    case splitView
    case findOnPage
    case readerMode

    public var title: String {
        switch self {
        case .askPage: return "Ask Ohm"
        case .copyLink: return "Copy Link"
        case .splitView: return "Split"
        case .findOnPage: return "Find"
        case .readerMode: return "Reader"
        }
    }

    public var symbolName: String {
        switch self {
        case .askPage: return OhmSymbol.ask
        case .copyLink: return "link"
        case .splitView: return "rectangle.split.2x1"
        case .findOnPage: return "doc.text.magnifyingglass"
        case .readerMode: return "book"
        }
    }

    public var isAccentAsk: Bool { self == .askPage }
}

/// Interactive scope filter chip shown in the Command Deck rail while searching or browsing.
public enum CommandDeckScopeChip: String, CaseIterable, Equatable, Sendable {
    case all
    case tabs
    case history
    case commands
    case ask

    public var title: String {
        switch self {
        case .all: return "All"
        case .tabs: return "Tabs"
        case .history: return "History"
        case .commands: return "Commands"
        case .ask: return "Ask"
        }
    }

    public var symbolName: String {
        switch self {
        case .all: return "magnifyingglass"
        case .tabs: return "square.on.square"
        case .history: return "clock"
        case .commands: return "command"
        case .ask: return OhmSymbol.ask
        }
    }

    /// Canonical prefix inserted into the text field when the user taps a chip on mobile or macOS.
    public var queryPrefix: String {
        switch self {
        case .all: return ""
        case .tabs: return "@tabs "
        case .history: return "@history "
        case .commands: return "@commands "
        case .ask: return "/ask "
        }
    }

    public var commandBarScope: CommandBarScope? {
        switch self {
        case .all: return .all
        case .tabs: return .tabs
        case .history: return .history
        case .commands: return .commands
        case .ask: return nil
        }
    }
}

public extension CommandBarScope {
    var displayTitle: String {
        switch self {
        case .all: return "All"
        case .tabs: return "Tabs"
        case .history: return "History"
        case .commands: return "Commands"
        }
    }
}

public enum CommandDeckModel {
    private static let questionPrefixes = [
        "ask ", "why ", "how ", "what ", "who ", "when ", "where ",
        "summarize", "explain", "compare", "tell me ", "can you ", "find "
    ]

    /// Normalizes a URL string for exact active-page equality checks (strips scheme, `www.`, trailing `/`, lowercases).
    public static func normalizedURLKey(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for prefix in ["https://", "http://"] where s.hasPrefix(prefix) {
            s.removeFirst(prefix.count)
            break
        }
        if s.hasPrefix("www.") {
            s.removeFirst(4)
        }
        while s.hasSuffix("/") {
            s.removeLast()
        }
        return s
    }

    /// Extracts a clean display host (`news.ycombinator.com`) from a URL or domain string.
    public static func displayHost(for raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let navString = BrowserStore.navigationURL(for: trimmed),
           let host = URL(string: navString)?.host, !host.isEmpty {
            return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        }
        if let url = URL(string: trimmed), let host = url.host, !host.isEmpty {
            return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        }
        return trimmed
    }

    /// True when `input` matches the currently open non-blank tab's URL (prefilled on ⌘L or tapping the URL bar).
    public static func matchesActivePage(input: String, activeURL: String?) -> Bool {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let activeURL,
              !activeURL.isEmpty,
              !activeURL.hasPrefix("about:") else { return false }
        return normalizedURLKey(trimmed) == normalizedURLKey(activeURL)
    }

    /// Parses leading `@tabs`, `@history`, or `@commands` prefixes into a scope + remaining query.
    public static func parseScopePrefix(_ input: String) -> (CommandBarScope, String)? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        for (prefix, scope): (String, CommandBarScope) in [
            ("@tabs", .tabs), ("@tab", .tabs),
            ("@history", .history), ("@hist", .history),
            ("@commands", .commands), ("@cmd", .commands), ("@command", .commands)
        ] {
            if lower == prefix {
                return (scope, "")
            }
            if lower.hasPrefix(prefix + " ") {
                let rest = String(trimmed.dropFirst(prefix.count + 1)).trimmingCharacters(in: .whitespacesAndNewlines)
                return (scope, rest)
            }
        }
        return nil
    }

    /// Strips any active `@scope` or `/ask` prefix from `input`, returning the bare user query.
    public static func stripControlPrefixes(_ input: String) -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if let (_, rest) = parseScopePrefix(trimmed) {
            return rest
        }
        let lower = trimmed.lowercased()
        if lower == "/ask" { return "" }
        if lower.hasPrefix("/ask ") {
            return String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return trimmed
    }

    /// Classifies live input into one universal intent shared across macOS, iPad, and iPhone.
    public static func classify(
        input: String,
        activeScope: CommandBarScope = .all,
        activeURL: String?,
        activeTitle: String?,
        isPrivate: Bool
    ) -> CommandDeckIntent {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)

        if activeScope != .all {
            return .scoped(activeScope, query: trimmed)
        }
        if let (parsed, rest) = parseScopePrefix(trimmed) {
            return .scoped(parsed, query: rest)
        }
        if trimmed.isEmpty {
            return .idle
        }
        if matchesActivePage(input: trimmed, activeURL: activeURL) {
            let host = displayHost(for: activeURL ?? trimmed)
            let title = (activeTitle?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                ? activeTitle!
                : host
            return .currentPage(host: host, title: title)
        }

        let lower = trimmed.lowercased()
        if !isPrivate {
            if lower == "/ask" || lower.hasPrefix("/ask ") {
                let prompt = lower == "/ask" ? "" : String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespacesAndNewlines)
                return .ask(prompt: prompt)
            }
        }

        if let navString = BrowserStore.navigationURL(for: trimmed),
           let host = URL(string: navString)?.host, !host.isEmpty {
            let cleanHost = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
            return .navigate(host: cleanHost)
        }

        if !isPrivate && (trimmed.contains("?") || questionPrefixes.contains { lower.hasPrefix($0) }) {
            return .ask(prompt: trimmed)
        }

        return .search(query: trimmed)
    }

    /// Contextual quick actions for the active page (omits Ask in Private Spaces and Split on iPhone).
    public static func quickActions(isPrivate: Bool, supportsSplit: Bool) -> [CommandDeckQuickAction] {
        var actions: [CommandDeckQuickAction] = []
        if !isPrivate { actions.append(.askPage) }
        actions.append(.copyLink)
        if supportsSplit { actions.append(.splitView) }
        actions.append(.findOnPage)
        actions.append(.readerMode)
        return actions
    }

    /// Interactive scope filter chips for browsing/searching (omits Ask in Private Spaces).
    public static func scopeChips(isPrivate: Bool) -> [CommandDeckScopeChip] {
        isPrivate ? [.all, .tabs, .history, .commands] : [.all, .tabs, .history, .commands, .ask]
    }

    /// Active scope chip corresponding to the current intent.
    public static func activeScopeChip(for intent: CommandDeckIntent) -> CommandDeckScopeChip {
        switch intent {
        case .ask: return .ask
        case .scoped(let scope, _):
            switch scope {
            case .all: return .all
            case .tabs: return .tabs
            case .history: return .history
            case .commands: return .commands
            }
        default: return .all
        }
    }
}

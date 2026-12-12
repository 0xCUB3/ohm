import Foundation

/// A quick-search bang: `!gh swift-evolution` opens GitHub's own search instead of the web search.
public struct QuickSearchBang: Sendable, Hashable {
    public let trigger: String
    public let name: String
    public let symbolName: String
    /// Display host for the site, e.g. `github.com`.
    public let host: String
    /// Search URL with `%s` standing in for the encoded query.
    let template: String

    init(_ trigger: String, _ name: String, _ symbolName: String, _ template: String) {
        self.trigger = trigger
        self.name = name
        self.symbolName = symbolName
        self.template = template
        let host = URL(string: template)?.host ?? template
        self.host = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    public var homeURL: String { "https://" + (URL(string: template)?.host ?? host) }

    /// The search URL for `query`, with everything outside RFC 3986's unreserved set percent-encoded.
    public func url(for query: String) -> String {
        template.replacingOccurrences(of: "%s", with: query.addingPercentEncoding(withAllowedCharacters: Self.unreserved) ?? query)
    }

    public static let all: [QuickSearchBang] = [
        .init("gh", "GitHub", "chevron.left.forwardslash.chevron.right", "https://github.com/search?q=%s"),
        .init("mdn", "MDN Web Docs", "book.closed", "https://developer.mozilla.org/en-US/search?q=%s"),
        .init("w", "Wikipedia", "character.book.closed", "https://en.wikipedia.org/w/index.php?search=%s"),
        .init("yt", "YouTube", "play.rectangle", "https://www.youtube.com/results?search_query=%s"),
        .init("npm", "npm", "shippingbox", "https://www.npmjs.com/search?q=%s"),
        .init("pypi", "PyPI", "shippingbox", "https://pypi.org/search/?q=%s"),
        .init("crates", "crates.io", "shippingbox", "https://crates.io/search?q=%s"),
        .init("so", "Stack Overflow", "questionmark.bubble", "https://stackoverflow.com/search?q=%s"),
        .init("arxiv", "arXiv", "doc.text", "https://arxiv.org/search/?query=%s&searchtype=all"),
        .init("swift", "Swift Package Index", "swift", "https://swiftpackageindex.com/search?query=%s"),
        .init("g", "Google", "magnifyingglass", "https://www.google.com/search?q=%s"),
        .init("ddg", "DuckDuckGo", "magnifyingglass", "https://duckduckgo.com/?q=%s"),
        .init("kagi", "Kagi", "magnifyingglass", "https://kagi.com/search?q=%s"),
        .init("r", "Reddit", "bubble.left.and.bubble.right", "https://www.reddit.com/search/?q=%s")
    ]

    private static let byTrigger = Dictionary(uniqueKeysWithValues: all.map { ($0.trigger, $0) })
    private static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    /// Parses `!trigger query` (trigger case-insensitive). Nil unless the input starts with a known bang
    /// and has a non-empty query after it.
    public static func parse(_ input: String) -> (bang: QuickSearchBang, query: String)? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix("!") else { return nil }
        let body = text.dropFirst()
        let trigger = body.prefix { !$0.isWhitespace }
        guard let bang = byTrigger[trigger.lowercased()] else { return nil }
        let query = body.dropFirst(trigger.count).trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty ? nil : (bang, query)
    }

    /// Bangs whose trigger starts with `partial` (case-insensitive), in catalog order.
    public static func matching(_ partial: String) -> [QuickSearchBang] {
        let partial = partial.lowercased()
        return all.filter { $0.trigger.hasPrefix(partial) }
    }
}

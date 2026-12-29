import Foundation
import OhmCore

/// A tab attached to a message, open on the device that sends it. The Mac that takes it knows that device by its
/// authenticated link, so nothing here claims one.
public struct RemoteChatAttachedTab: Codable, Sendable, Equatable {
    // MARK: - Static Variables

    public static let maxTabs = 8
    /// What the excerpts of one message hold together.
    public static let maxExcerptBytes = 20_000
    private static let maxTitleLength = 300
    private static let maxAddressLength = 4_096

    // MARK: - Variables

    public let tabID: UUID
    public let url: String
    public let title: String
    /// What the page said as the message was sent, without its secrets.
    public let excerpt: String?

    // MARK: - Initializers

    /// Nil unless `url` is on the web.
    public init?(tabID: UUID, url: String, title: String, excerpt: String? = nil) {
        guard url.utf8.count <= Self.maxAddressLength, var parts = URLComponents(string: url),
            ["http", "https"].contains(parts.scheme?.lowercased()), parts.host?.isEmpty == false
        else { return nil }
        (parts.user, parts.password) = (nil, nil)
        guard let address = parts.string else { return nil }
        let words = title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let text = excerpt.map(SecretRedactor.redact)?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.tabID = tabID
        self.url = address
        self.title = String((words.isEmpty ? parts.host ?? "" : words).prefix(Self.maxTitleLength))
        self.excerpt = text?.isEmpty == false ? text : nil
    }

    // MARK: - Actions

    /// `tabs` as a message may carry them, each once and checked again, with excerpts that fit it together. Both the
    /// device that sends them and the Mac that takes them go by this.
    public static func bounded(_ tabs: [RemoteChatAttachedTab]) -> [RemoteChatAttachedTab] {
        var seen = Set<UUID>()
        var left = maxExcerptBytes
        var taken: [RemoteChatAttachedTab] = []
        for tab in tabs where taken.count < maxTabs && seen.insert(tab.tabID).inserted {
            // Redacted whole, before the cut could split a secret in two.
            let text = tab.excerpt.map {
                String(decoding: SecretRedactor.redact($0).utf8.prefix(left), as: UTF8.self)
            }
            guard let checked = RemoteChatAttachedTab(tabID: tab.tabID, url: tab.url, title: tab.title, excerpt: text)
            else { continue }
            left -= min(left, checked.excerpt?.utf8.count ?? 0)
            taken.append(checked)
        }
        return taken
    }
}

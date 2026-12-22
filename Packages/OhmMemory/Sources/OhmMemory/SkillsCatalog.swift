import Foundation
import OhmCore

public struct SiteSkillSummary: Sendable, Equatable, Codable {
    public let name: String
    public let domain: String
    public let summary: String

    public init(name: String, domain: String, summary: String) {
        self.name = name
        self.domain = domain
        self.summary = summary
    }
}

public struct SiteSkill: Sendable, Equatable, Codable {
    public let name: String
    public let domain: String
    public let summary: String
    public let markdown: String

    public init(name: String, domain: String, summary: String, markdown: String) {
        self.name = name
        self.domain = domain
        self.summary = summary
        self.markdown = markdown
    }
}

/// The site playbooks agents read, and the sites each is for. The Ask pack
/// says what a playbook says; which exist and where they apply is compiled,
/// since a saved note follows a playbook's domains.
public enum SkillsCatalog {
    public static func list(in pack: AskPack = .current) -> [SiteSkillSummary] {
        sites.map { SiteSkillSummary(name: $0.name, domain: $0.domain, summary: pack.playbook($0.name).summary) }
    }

    public static func show(name: String, in pack: AskPack = .current) -> SiteSkill? {
        let key = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return sites.first { $0.name == key }.map { skill($0, in: pack) }
    }

    /// The Ohm skill as the `SKILL.md` a coding agent loads from its own skills folder. Catalog skills carry no front
    /// matter, because Ohm routes those itself.
    public static var agentSkillFile: String {
        let pack = AskPack.current
        return pack[.agentSkill].replacingOccurrences(of: "{{playbook}}", with: pack.playbook("ohm").markdown) + "\n"
    }

    /// Returns the skill whose domain or alias equals `host` or is a dot-bounded suffix of it; the longest domain wins.
    public static func matching(host: String?, in pack: AskPack = .current) -> SiteSkill? {
        site(for: host).map { skill($0, in: pack) }
    }

    /// Every domain the matching skill covers (its own domain plus aliases), so a note saved for `x.com` also routes
    /// on `twitter.com`. Empty when no skill matches.
    public static func aliasDomains(forHost host: String?) -> [String] {
        guard let site = site(for: host) else { return [] }
        return [site.domain] + (aliases[site.name] ?? [])
    }

    private static func skill(_ site: Site, in pack: AskPack) -> SiteSkill {
        let playbook = pack.playbook(site.name)
        return SiteSkill(name: site.name, domain: site.domain, summary: playbook.summary, markdown: playbook.markdown)
    }

    private static func site(for host: String?) -> Site? {
        guard
            let host = host?.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
                .lowercased(),
            !host.isEmpty
        else {
            return nil
        }
        return
            domainIndex
            .filter { host == $0.domain || host.hasSuffix("." + $0.domain) }
            .max { $0.domain.count < $1.domain.count }?.site
    }

    /// Extra domains that share a skill's layout. Amazon and Google Search list exact `www.` hosts so AWS,
    /// Drive, Maps, and Cloud never inherit a storefront or search playbook.
    private static let aliases: [String: [String]] = [
        "youtube": ["youtu.be"],
        "notion": ["notion.site", "notion.com"],
        "ietf": ["rfc-editor.org"],
        "x": ["twitter.com"],
        "amazon": [
            "www.amazon.co.uk", "www.amazon.ca", "www.amazon.de", "www.amazon.fr", "www.amazon.co.jp", "www.amazon.in",
        ],
        "stackoverflow": [
            "stackexchange.com", "superuser.com", "serverfault.com", "askubuntu.com", "mathoverflow.net",
        ],
        "hugging-face": ["hf.co"],
        "crates": ["docs.rs"],
    ]

    private typealias Site = (name: String, domain: String)

    private static let domainIndex: [(domain: String, site: Site)] = sites.flatMap { site in
        ([site.domain] + (aliases[site.name] ?? [])).map { (domain: $0, site: site) }
    }

    private static let sites: [Site] = [
        ("youtube", "youtube.com"),
        ("github", "github.com"),
        ("gmail", "mail.google.com"),
        ("slack", "app.slack.com"),
        ("notion", "notion.so"),
        ("linear", "linear.app"),
        ("google-docs", "docs.google.com"),
        ("google-sheets", "sheets.google.com"),
        ("google-search", "www.google.com"),
        ("linkedin", "linkedin.com"),
        ("calendar", "calendar.google.com"),
        ("x", "x.com"),
        ("reddit", "reddit.com"),
        ("amazon", "www.amazon.com"),
        ("wikipedia", "wikipedia.org"),
        ("stackoverflow", "stackoverflow.com"),
        ("hacker-news", "news.ycombinator.com"),
        ("arxiv", "arxiv.org"),
        ("apple-developer", "developer.apple.com"),
        ("mdn", "developer.mozilla.org"),
        ("ietf", "ietf.org"),
        ("substack", "substack.com"),
        ("stripe-docs", "docs.stripe.com"),
        ("hugging-face", "huggingface.co"),
        ("npm", "npmjs.com"),
        ("pypi", "pypi.org"),
        ("crates", "crates.io"),
        ("wolfram-alpha", "wolframalpha.com"),
        ("cambridge-dictionary", "dictionary.cambridge.org"),
        ("ohm", "ohm.local"),
    ]
}

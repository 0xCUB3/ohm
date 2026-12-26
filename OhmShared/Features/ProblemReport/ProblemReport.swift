import CryptoKit
import Foundation
import OhmCore

/// A problem as it leaves Ohm. Every field is a fixed value of Ohm's own, apart from the site's host, which only the
/// person adds, and their note, whose secrets are gone before it is kept.
struct ProblemReport: Encodable, Equatable, Sendable {
    // MARK: - Types

    enum Platform: String, Encodable, Sendable {
        case macOS, iOS, iPadOS
    }

    enum Layout: String, Encodable, Sendable {
        case sidebar
        case topBar = "top bar"
        case compact
    }

    /// An event and how long before the report it happened.
    struct Event: Encodable, Equatable, Sendable {
        let event: ProblemReportEvent
        let secondsAgo: Int

        private enum CodingKeys: String, CodingKey { case event, secondsAgo }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(event.summary, forKey: .event)
            try container.encode(secondsAgo, forKey: .secondsAgo)
        }
    }

    /// How one turn of Ask went: the kinds of its tools, how long each took, and how it ended.
    struct AskSummary: Encodable, Equatable, Sendable {
        private static let toolLimit = 20

        let outcome: String
        let tools: [String]
        /// What tells its failure from another, as an event's does.
        fileprivate let failure: String?

        private enum CodingKeys: String, CodingKey { case outcome, tools }

        init(turn: BrowserAskTurn) {
            let failed = turn.state.failureMessage.map { ProblemReportEvent.askFailed(AskFailure($0).category) }
            failure = failed?.failure
            outcome =
                switch turn.state {
                case .running: "Ask running"
                case .done: "Ask done"
                case .failed: failed?.summary ?? "Ask failed"
                case .stopped, .redirected: "Ask stopped"
                }
            tools = turn.steps.compactMap(ProblemReportEvent.init(step:)).suffix(Self.toolLimit).map(\.summary)
        }
    }

    // MARK: - Static Variables

    /// The longest address GitHub and every browser in between take without cutting it short.
    static let maximumURLLength = 6_000

    // MARK: - Variables

    /// The same for the same kind of failure, whoever reports it and whenever.
    let id: String
    let version: String
    let build: String
    let commit: String?
    let platform: Platform
    let osVersion: String
    let engine: String?
    let contentBlocking: Bool?
    let layout: Layout
    let siteHost: String?
    let askSummary: AskSummary?
    private(set) var events: [Event]
    private(set) var note: String

    // MARK: - Initializers

    init(
        about: BrowserAboutBuildInformation, platform: Platform, osVersion: String, engine: EngineKind?,
        contentBlocking: Bool?, layout: Layout, siteHost: String?, askSummary: AskSummary?, events: [Event],
        note: String
    ) {
        version = about.version
        build = about.build
        commit = about.commit
        self.platform = platform
        self.osVersion = osVersion
        self.engine = engine?.name
        self.contentBlocking = contentBlocking
        self.layout = layout
        self.siteHost = siteHost
        self.askSummary = askSummary
        self.events = events
        self.note = SecretRedactor.redact(note.trimmingCharacters(in: .whitespacesAndNewlines))
        let failures = Set(events.compactMap(\.event.failure) + [askSummary?.failure].compactMap(\.self)).sorted()
        let shape = ([platform.rawValue, engine?.name ?? ""] + failures).joined(separator: "\n")
        id = SHA256.hash(data: Data(shape.utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Actions - Formats

    /// The report as Markdown, which Discord and GitHub both show.
    func markdownSummary() -> String {
        var details = [
            "Report: \(id)", "Ohm: \(version) (\(build))" + (commit.map { ", commit \($0)" } ?? ""),
            "System: \(platform.rawValue) \(osVersion)", "Layout: \(layout.rawValue)",
        ]
        if let engine { details.append("Engine: \(engine)") }
        if let contentBlocking { details.append("Content blocking: \(contentBlocking ? "on" : "off")") }
        if let siteHost { details.append("Site: \(siteHost)") }
        let sections: [(title: String, lines: [String])] = [
            ("What went wrong", note.isEmpty ? [] : [note]),
            ("Details", details.map { "- \($0)" }),
            ("Ask", askSummary.map { ([$0.outcome] + $0.tools).map { "- \($0)" } } ?? []),
            ("Before the report", events.map { "- \($0.secondsAgo)s ago: \($0.event.summary)" }),
        ]
        return sections.filter { !$0.lines.isEmpty }
            .map { "**\($0.title)**\n" + $0.lines.joined(separator: "\n") }
            .joined(separator: "\n\n")
    }

    func jsonData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    /// A new issue on GitHub with the report filled in. One too long for an address loses its oldest events first, and
    /// then the end of its note.
    func githubIssueURL() -> URL {
        var report = self
        var url = report.unboundedIssueURL
        while url.absoluteString.utf8.count > Self.maximumURLLength {
            if !report.events.isEmpty {
                report.events.removeFirst((report.events.count + 1) / 2)
            } else if !report.note.isEmpty {
                // By scalar, since one character can hold any number of them.
                report.note = String(report.note.unicodeScalars.prefix(report.note.unicodeScalars.count * 3 / 4))
            } else {
                break
            }
            url = report.unboundedIssueURL
        }
        return url
    }

    private var unboundedIssueURL: URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "github.com"
        components.path = "/0xCUB3/Ohm/issues/new"
        components.queryItems = [
            URLQueryItem(name: "title", value: "Problem report \(id)"),
            URLQueryItem(name: "body", value: markdownSummary()),
        ]
        // GitHub reads a plus sign in a query as a space.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = components.url else { preconditionFailure("A fixed address and encoded text make a URL") }
        return url
    }
}

import ActivityKit
import Foundation

/// The one Live Activity for every agent at work, on whichever Mac.
struct AgentActivity: ActivityAttributes {
    /// The runs as the card shows them: one by name, the next most urgent in a line each, and how many there are beside
    /// the first.
    struct ContentState: Codable, Hashable {
        // MARK: - Static Variables

        /// How many runs get a line of their own below the lead.
        private static let rowLimit = 2
        /// ActivityKit drops an update past 4 KB without a word, so this stays well below.
        private static let sizeLimit = 3500
        /// How long what an agent was last seen doing counts as what it does now: three times as long as a Mac at work
        /// goes without a word.
        static let freshness: TimeInterval = 15 * 60

        // MARK: - Variables

        var lead: AgentRun
        /// Nil also in a card that an earlier version of Ohm made.
        var rows: [AgentRun]?
        var others = 0
        /// Whether to name the Mac, which only matters with several.
        var namesMac = false
        /// Nil in cards made before this choice existed (shown by default).
        var showsElapsed: Bool?
        /// When the lead was last known to be so.
        var updatedAt = Date()

        /// When it is too old to call now. Nil for an offline Mac, which is said to be, and an outcome, which stays true.
        var staleAt: Date? {
            lead.isOpen && lead.state != .unreachable ? updatedAt.addingTimeInterval(Self.freshness) : nil
        }

        /// Opens the chat it is about.
        var link: URL { lead.link }

        /// Every run it names.
        var runs: [AgentRun] { [lead] + (rows ?? []) }

        /// The card without what doesn't show, for telling whether there is anything to update.
        var outline: ContentState {
            var outline = self
            outline.updatedAt = .distantPast
            return outline
        }

        private var fits: Bool { (try? JSONEncoder().encode(self)).map { $0.count <= Self.sizeLimit } ?? false }

        // MARK: - Initializers

        /// Nil without any run.
        init?(of runs: [AgentRun], at now: Date = .now, settings: AgentActivitySettings = .standard) {
            let ranked = AgentRun.ranked(runs)
            guard let first = ranked.first else { return nil }
            let redactedLead = settings.redacted(first)
            lead = redactedLead.clipped(title: 160, words: 480)
            let showsList = settings.layout == .list
            others = showsList ? ranked.count - 1 : 0
            namesMac = settings.effectiveShowsMac && Set(runs.map(\.macID)).count > 1
            showsElapsed = settings.effectiveShowsElapsed ? nil : false
            updatedAt = first.quietSince ?? now
            var rows: [AgentRun] =
                showsList
                ? ranked.dropFirst().prefix(Self.rowLimit).map { run in
                    var row = settings.redacted(run).clipped(title: 120, words: 160)
                    (row.stepCount, row.providerTitle) = (nil, nil)
                    return row
                }
                : []
            self.rows = rows
            while !fits, !rows.isEmpty {
                rows.removeLast()
                self.rows = rows
            }
            if !fits || !settings.effectiveShowsStatusText { lead.words = "" }
        }
    }
}

extension AgentRun {
    // MARK: - Variables

    /// Opens the run's chat in Ohm. It carries the chat's ID and nothing else, since any app may open one.
    var link: URL { URL(string: "ohm://chat/\(id.uuidString)")! }

    // MARK: - Actions

    /// The chat a link names.
    static func chatID(in link: URL) -> UUID? {
        guard link.scheme?.lowercased() == "ohm", link.host()?.lowercased() == "chat" else { return nil }
        return UUID(uuidString: link.lastPathComponent)
    }

    /// The run with no more than a card has room for, its title and words at most so many bytes long.
    fileprivate func clipped(title titleLimit: Int, words wordLimit: Int) -> AgentRun {
        var run = self
        run.title = title.clipped(toBytes: titleLimit)
        run.words = words.clipped(toBytes: wordLimit)
        run.macName = macName.clipped(toBytes: 80)
        run.workspaceName = workspaceName?.clipped(toBytes: 80)
        run.providerTitle = providerTitle?.clipped(toBytes: 80)
        // The words say what it asks already.
        run.question = question.map { Question(id: $0.id, summary: "", takesYesOrNo: $0.takesYesOrNo) }
        (run.routedCallIDs, run.parentSessionID, run.isWatched) = (nil, nil, false)
        return run
    }
}

extension String {
    fileprivate func clipped(toBytes limit: Int) -> String {
        guard utf8.count > limit else { return self }
        var (kept, size) = ("", 0)
        for character in self {
            size += character.utf8.count
            guard size <= limit - 3 else { break }
            kept.append(character)
        }
        return kept + "…"
    }
}

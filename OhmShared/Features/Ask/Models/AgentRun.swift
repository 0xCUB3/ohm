import Foundation

/// An agent's work in a chat, as the devices that don't run it see it. The Mac that runs the chat says what it is, and
/// notifications, the app's badge and the Live Activity are all drawn from this one value.
///
/// A run lasts until the person knows how it went: while it is there it is at work, or it calls for them. Once they
/// saw the reply or the failure, on any device, there is no run, and nothing of it is left on any screen.
struct AgentRun: Codable, Hashable, Sendable, Identifiable {
    // MARK: - Types

    enum State: String, Codable, Sendable {
        case running, needsYou, finished, failed
        /// Its Mac had it at work when last heard from. Only the device that lost the Mac says so.
        case unreachable
    }

    /// What a run waits for the person to answer.
    struct Question: Codable, Hashable, Sendable {
        let id: UUID
        let summary: String
        /// Whether a yes or no from outside Ohm will do. A payment, a sign-in and a folder are seen to in the chat.
        let takesYesOrNo: Bool
    }

    // MARK: - Variables

    /// The chat, by its Mac's ID for it.
    let id: UUID
    let turnID: UUID
    /// The Mac that runs it, which a Mac adds as it tells other devices.
    var macID = UUID(uuid: UUID_NULL)
    var macName = ""
    var state: State
    /// The chat's title, and in a few words what the agent does, asks or came to. Empty for a chat in a Space that
    /// takes unlocking.
    var title = ""
    var words = ""
    var workspaceName: String? = nil
    var providerTitle: String? = nil
    var stepCount: Int? = nil
    var startedAt: Date
    var changedAt: Date
    var question: Question?
    /// Whether the person has the chat in front of them on some device, which leaves nothing to tell them.
    var isWatched = false

    /// Whether the person has something to answer or read.
    var calls: Bool { [.needsYou, .finished, .failed].contains(state) }

    /// Names what the run calls for: the same for as long as it is the same question, reply or failure.
    var callID: String {
        [id.uuidString, turnID.uuidString, state.rawValue, question?.id.uuidString ?? ""].joined(separator: "/")
    }

    /// The run without what changes from one moment to the next, for telling whether there is news.
    var outline: AgentRun {
        var outline = self
        if !calls {
            outline.words = ""
            outline.stepCount = nil
        }
        return outline
    }

    /// The run once the person answered its question, before its Mac says so.
    var answered: AgentRun {
        var answered = self
        answered.state = .running
        answered.question = nil
        answered.words = ""
        return answered
    }

    private var rank: Int {
        switch state {
        case .needsYou: 0
        case .running: 1
        case .unreachable: 2
        case .failed: 3
        case .finished: 4
        }
    }

    // MARK: - Actions

    /// Orders runs by urgency: those waiting for the person, then at work, unreachable, failed, and finished, newest
    /// first within each group.
    static func ranked(_ runs: [AgentRun]) -> [AgentRun] {
        runs.sorted { ($0.rank, $1.changedAt, $0.id.uuidString) < ($1.rank, $0.changedAt, $1.id.uuidString) }
    }

    /// The run to show where there is room for one.
    static func lead(of runs: [AgentRun]) -> AgentRun? { ranked(runs).first }
}

/// Says which runs to tell the person of, each question, reply and failure once, and none they are watching.
///
/// A reply or failure rings only when the bell knew its turn at work, so marking an old chat unread stays quiet.
struct AgentBell {
    // MARK: - Variables

    /// The turn each chat has at work, whose end hasn't rung, and the question of it that has.
    private var open: [UUID: (turnID: UUID, rungQuestion: UUID?)] = [:]

    // MARK: - Actions

    mutating func rings(for runs: [AgentRun]) -> [AgentRun] {
        let chats = Set(runs.map(\.id))
        open = open.filter { chats.contains($0.key) }
        return runs.filter { run in
            switch run.state {
            case .running, .unreachable:
                if open[run.id]?.turnID != run.turnID { open[run.id] = (run.turnID, nil) }
                return false
            case .needsYou:
                let isKnown = open[run.id]?.turnID == run.turnID
                if !isKnown { open[run.id] = (run.turnID, nil) }
                guard !run.isWatched, open[run.id]?.rungQuestion != run.question?.id else { return false }
                open[run.id]?.rungQuestion = run.question?.id
                return true
            case .finished, .failed:
                guard open[run.id]?.turnID == run.turnID, !run.isWatched else { return false }
                open[run.id] = nil
                return true
            }
        }
    }
}

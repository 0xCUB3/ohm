import ActivityKit
import AppIntents
import Foundation

/// The one Live Activity for every agent at work, on whichever Mac.
struct AgentActivity: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        struct SecondaryRun: Codable, Hashable {
            let id: UUID
            let title: String
            let state: AgentRun.State
            let words: String
            var startedAt: Date? = nil
            var workspaceName: String? = nil

            /// Opens this secondary run's chat in Ohm.
            var link: URL { URL(string: "ohm://chat/\(id.uuidString)")! }
        }

        /// The run it is about now, the next most urgent active run (when 2+ are open), and how many more are open.
        var lead: AgentRun
        var others = 0
        var secondary: SecondaryRun? = nil
        /// Whether to name the Mac, which only matters with several.
        var namesMac = false
        var updatedAt = Date()
    }

    // MARK: - Static Variables

    /// How long what an agent was last seen doing counts as what it does now.
    private static let freshness: TimeInterval = 5 * 60
    /// How long an outcome stays on the Lock Screen when nobody opens it.
    private static let outcomeLife: TimeInterval = 15 * 60

    // MARK: - Actions

    /// Brings the activity in line with `runs`: there while any is at work or waits, then showing how the last one
    /// went, and gone once that is seen. Only an app on screen may start one, so `canStart` says whether it is.
    static func show(_ runs: [AgentRun], canStart: Bool) async {
        let activities = Activity<AgentActivity>.activities
        let shown = activities.first { [.active, .stale].contains($0.activityState) }
        let ranked = AgentRun.ranked(runs)
        guard let lead = ranked.first else {
            for activity in activities { await activity.end(nil, dismissalPolicy: .immediate) }
            return
        }
        let open = ranked.filter { ![.finished, .failed].contains($0.state) }
        let otherOpen = open.filter { $0.id != lead.id }
        let secondary = otherOpen.first.map {
            ContentState.SecondaryRun(
                id: $0.id, title: $0.title, state: $0.state, words: $0.words,
                startedAt: $0.startedAt, workspaceName: $0.workspaceName)
        }
        let state = ContentState(
            lead: lead, others: otherOpen.count, secondary: secondary,
            namesMac: Set(runs.map(\.macID)).count > 1)
        let content = ActivityContent(
            state: state, staleDate: lead.state == .running ? .now.addingTimeInterval(freshness) : nil,
            relevanceScore: lead.state == .needsYou ? 100 : 50)
        if open.isEmpty {
            await shown?.end(content, dismissalPolicy: .after(.now.addingTimeInterval(outcomeLife)))
        } else if let shown {
            guard shown.content.state.says != state.says else { return }
            await shown.update(content)
        } else if canStart, ActivityAuthorizationInfo().areActivitiesEnabled {
            for old in activities { await old.end(nil, dismissalPolicy: .immediate) }
            _ = try? Activity.request(attributes: AgentActivity(), content: content)
        }
    }
}

extension AgentActivity.ContentState {
    fileprivate struct Rendered: Equatable {
        let leadID: UUID
        let turnID: UUID
        let macID: UUID
        let macName: String
        let state: AgentRun.State
        let title: String
        let words: String
        let workspaceName: String?
        let stepCount: Int?
        let startedAt: Date?
        let finishedAt: Date?
        let questionID: UUID?
        let takesYesOrNo: Bool?
        let others: Int
        let secondaryID: UUID?
        let secondaryTitle: String?
        let secondaryState: AgentRun.State?
        let secondaryWords: String?
        let secondaryWorkspaceName: String?
        let secondaryStartedAt: Date?
        let namesMac: Bool
    }

    /// Only the fields the Live Activity renders, so invisible updates never burn ActivityKit budget.
    fileprivate var says: Rendered {
        let showsDuration = lead.state == .finished || lead.state == .failed
        let showsStart = lead.state == .running || showsDuration
        let showsSecondaryTimer = others == 1 && secondary?.state == .running
        return Rendered(
            leadID: lead.id,
            turnID: lead.turnID,
            macID: lead.macID,
            macName: namesMac || lead.state == .unreachable ? lead.macName : "",
            state: lead.state,
            title: lead.title,
            words: lead.words,
            workspaceName: lead.workspaceName,
            stepCount: lead.stepCount,
            startedAt: showsStart ? lead.startedAt : nil,
            finishedAt: showsDuration ? lead.changedAt : nil,
            questionID: lead.question?.id,
            takesYesOrNo: lead.question?.takesYesOrNo,
            others: others,
            secondaryID: secondary?.id,
            secondaryTitle: secondary?.title,
            secondaryState: secondary?.state,
            secondaryWords: secondary?.words,
            secondaryWorkspaceName: secondary?.workspaceName,
            secondaryStartedAt: showsSecondaryTimer ? secondary?.startedAt : nil,
            namesMac: namesMac)
    }

    /// Opens the chat it is about.
    var link: URL { lead.link }
}

extension AgentRun {
    /// Opens the run's chat in Ohm. It carries the chat's ID and nothing else, since any app may open one.
    var link: URL { URL(string: "ohm://chat/\(id.uuidString)")! }

    /// The chat a link names.
    static func chatID(in link: URL) -> UUID? {
        guard link.scheme?.lowercased() == "ohm", link.host()?.lowercased() == "chat" else { return nil }
        return UUID(uuidString: link.lastPathComponent)
    }
}

/// Compact payload stored in Live Activity intent parameters to stay well below ActivityKit's 4 KB limit.
private struct AgentIntentPayload: Codable {
    let id: UUID
    let turnID: UUID
    let macID: UUID
    let macName: String
    let title: String
    let questionID: UUID?
    let takesYesOrNo: Bool?

    init(_ run: AgentRun, includeQuestion: Bool) {
        id = run.id
        turnID = run.turnID
        macID = run.macID
        macName = String(run.macName.prefix(80))
        title = String(run.title.prefix(120))
        questionID = includeQuestion ? run.question?.id : nil
        takesYesOrNo = includeQuestion ? run.question?.takesYesOrNo : nil
    }

    static func decode(from raw: String) -> Self? {
        try? JSONDecoder().decode(Self.self, from: Data(raw.utf8))
    }

    func encoded() -> String {
        (try? JSONEncoder().encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    func agentRun(state: AgentRun.State) -> AgentRun {
        AgentRun(
            id: id,
            turnID: turnID,
            macID: macID,
            macName: macName,
            state: state,
            title: title,
            startedAt: .distantPast,
            changedAt: .distantPast,
            question: questionID.map {
                AgentRun.Question(id: $0, summary: "", takesYesOrNo: takesYesOrNo ?? false)
            })
    }
}

/// Allow and Don't Allow on the Live Activity, once the device is unlocked. Ohm carries it out without opening.
struct AgentAnswerIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Answer Agent"
    static let isDiscoverable = false
    static let authenticationPolicy = IntentAuthenticationPolicy.requiresAuthentication
    /// What answers, which only Ohm itself sets.
    @MainActor static var answer: (@MainActor @Sendable (AgentRun, Bool) async -> Void)?

    @Parameter(title: "Run") var run: String
    @Parameter(title: "Allow") var isAllowed: Bool

    init() {}

    init(_ run: AgentRun, isAllowed: Bool) {
        self.run = AgentIntentPayload(run, includeQuestion: true).encoded()
        self.isAllowed = isAllowed
    }

    func perform() async throws -> some IntentResult {
        if let payload = AgentIntentPayload.decode(from: run) {
            await Self.answer?(payload.agentRun(state: .needsYou), isAllowed)
        }
        return .result()
    }
}

/// Stops a running agent from the Live Activity, once the device is unlocked. Ohm carries it out without opening.
struct AgentStopIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Stop Agent"
    static let isDiscoverable = false
    static let authenticationPolicy = IntentAuthenticationPolicy.requiresAuthentication
    /// What stops the run, which only Ohm itself sets.
    @MainActor static var stop: (@MainActor @Sendable (AgentRun) async -> Void)?

    @Parameter(title: "Run") var run: String

    init() {}

    init(_ run: AgentRun) {
        self.run = AgentIntentPayload(run, includeQuestion: false).encoded()
    }

    func perform() async throws -> some IntentResult {
        if let payload = AgentIntentPayload.decode(from: run) {
            await Self.stop?(payload.agentRun(state: .running))
        }
        return .result()
    }
}

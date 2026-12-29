import AppIntents
import Foundation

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

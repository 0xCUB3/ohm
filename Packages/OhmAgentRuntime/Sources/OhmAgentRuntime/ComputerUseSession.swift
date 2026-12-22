import Foundation
import OhmCore

/// One chat's use of other apps: whether its next action may run, and what the person already said no to.
struct ComputerUseSession {
    // MARK: - Variables

    let chatID = UUID()
    private(set) var gate = ComputerUseGate()
    /// Whether an action is under way, or waits for the person, and the ones waiting for it. One at a time keeps each
    /// answer with the action it was for.
    private var isBusy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    /// Whether an action ran since the task began.
    private(set) var isInUse = false
    /// Asked once per task: the agent goes on without them.
    private var declined: Set<ComputerQuestion> = []

    // MARK: - Actions

    /// Takes the one place for an action, or queues `turn` for it.
    mutating func enter(_ turn: CheckedContinuation<Void, Never>) {
        if isBusy { return waiting.append(turn) }
        isBusy = true
        turn.resume()
    }

    /// Hands the place to the next action.
    mutating func leave() {
        if waiting.isEmpty { isBusy = false } else { waiting.removeFirst().resume() }
    }

    /// Weighs an action on `target`, or throws when agents never use that app.
    mutating func propose(_ target: ComputerTarget) throws {
        gate.propose(isRefused: target.protection == .refused)
        guard target.protection != .refused else {
            throw AgentDispatchError.computerUseBlocked(
                "Computer use never reaches Ohm itself, password managers or system security prompts.")
        }
    }

    /// Throws when the person already said no to `question` in this task.
    func checkDeclined(_ question: ComputerQuestion) throws {
        if declined.contains(question) { throw Self.refusal(of: question) }
    }

    /// The person said no to `question`, or left it.
    mutating func decline(_ question: ComputerQuestion) -> AgentDispatchError {
        declined.insert(question)
        return Self.refusal(of: question)
    }

    /// The person allows the action, or already allowed its app.
    mutating func approve() { gate.approve() }

    /// macOS allows it.
    mutating func permit() { gate.permit() }

    /// Starts the action, or throws when a stop came first.
    mutating func act() throws {
        gate.act()
        isInUse = true
        guard gate.acts, !Task.isCancelled else { throw AgentDispatchError.sessionStopped }
    }

    mutating func stop() { gate.stop() }

    mutating func end() { isInUse = false }

    /// A new task may ask again.
    mutating func beginTask() {
        gate.resume()
        declined.removeAll()
    }

    private static func refusal(of question: ComputerQuestion) -> AgentDispatchError {
        let what =
            switch question.subject {
            case .use: "did not allow \(question.app.name)"
            case .permission(.accessibility): "did not give Ohm Accessibility, which using \(question.app.name) takes"
            case .permission(.screenRecording): "did not give Ohm Screen Recording, which a picture of it takes"
            }
        return .computerUseBlocked("The user \(what). Say so once, in a sentence, and go on without it.")
    }
}

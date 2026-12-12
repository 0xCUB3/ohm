import Foundation

/// What an agent's scripts and input wait for on one page: each evaluation and
/// each input by its identity, until the engine presents how it settled, the
/// wait runs out, or the page goes. Every wait ends exactly once. An input the
/// engine took stays undelivered until the engine says how it went, even
/// after its wait ran out, since the page may still take it.
@MainActor
struct EnginePageAgentWaits {
    // MARK: - Variables

    private var evaluations: [UUID: CheckedContinuation<PageScriptEvaluated?, Never>] = [:]
    private var inputs: [UUID: CheckedContinuation<PageInputDelivered?, Never>] = [:]
    private var undelivered: Set<UUID> = []
    /// Who waits for the engine to have delivered every input it took.
    private var deliveryWaits: [CheckedContinuation<Void, Never>] = []

    // MARK: - Actions - Presentations

    /// Ends the wait for the evaluation the engine settled, if any waits for it.
    mutating func settle(_ evaluated: PageScriptEvaluated) {
        evaluations.removeValue(forKey: evaluated.evaluationID)?.resume(returning: evaluated)
    }

    /// Ends the wait for the input the engine delivered, if any waits for it.
    mutating func settle(_ delivered: PageInputDelivered) {
        inputs.removeValue(forKey: delivered.inputID)?.resume(returning: delivered)
        undelivered.remove(delivered.inputID)
        endDeliveryWaitsIfDelivered()
    }

    // MARK: - Mutators

    mutating func wait(forEvaluation id: UUID, _ continuation: CheckedContinuation<PageScriptEvaluated?, Never>) {
        evaluations[id] = continuation
    }

    mutating func wait(forInput id: UUID, _ continuation: CheckedContinuation<PageInputDelivered?, Never>) {
        inputs[id] = continuation
        undelivered.insert(id)
    }

    /// Waits until the engine has said how it delivered every input it took,
    /// or the page went.
    mutating func waitForDeliveries(_ continuation: CheckedContinuation<Void, Never>) {
        deliveryWaits.append(continuation)
        endDeliveryWaitsIfDelivered()
    }

    /// Ends the wait for evaluation or input `id` empty-handed, when the
    /// engine took too long. The engine still owes an input its answer.
    mutating func expire(_ id: UUID) {
        evaluations.removeValue(forKey: id)?.resume(returning: nil)
        inputs.removeValue(forKey: id)?.resume(returning: nil)
    }

    /// Ends the wait for evaluation or input `id` empty-handed, when the
    /// engine refused it, so it owes no answer.
    mutating func refuse(_ id: UUID) {
        expire(id)
        undelivered.remove(id)
        endDeliveryWaitsIfDelivered()
    }

    /// The page went: every wait ends empty-handed.
    mutating func end() {
        let waitingEvaluations = evaluations
        let waitingInputs = inputs
        evaluations = [:]
        inputs = [:]
        undelivered = []
        for continuation in waitingEvaluations.values { continuation.resume(returning: nil) }
        for continuation in waitingInputs.values { continuation.resume(returning: nil) }
        endDeliveryWaitsIfDelivered()
    }

    private mutating func endDeliveryWaitsIfDelivered() {
        guard undelivered.isEmpty, !deliveryWaits.isEmpty else { return }
        let waiting = deliveryWaits
        deliveryWaits = []
        for continuation in waiting { continuation.resume() }
    }
}

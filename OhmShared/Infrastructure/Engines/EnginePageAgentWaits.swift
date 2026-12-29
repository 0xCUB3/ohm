import Foundation

/// What an agent's scripts and input wait for on one page: each evaluation and
/// each input by its identity, until the engine presents how it settled, the
/// wait runs out, or the page goes. Every wait ends at most once. An input the
/// engine took stays undelivered until the engine says how it went, even
/// after its wait ran out, since the page may still take it.
@MainActor
struct EnginePageAgentWaits {
    // MARK: - Variables

    private var evaluations: [UUID: @MainActor (PageScriptEvaluated?) -> Void] = [:]
    private var inputs: [UUID: @MainActor (PageInputDelivered?) -> Void] = [:]
    private var undelivered: Set<UUID> = []
    private var deliveryWaits: [UUID: @MainActor () -> Void] = [:]

    // MARK: - Actions - Presentations

    mutating func settle(_ evaluated: PageScriptEvaluated) {
        evaluations.removeValue(forKey: evaluated.evaluationID)?(evaluated)
    }

    mutating func settle(_ delivered: PageInputDelivered) {
        inputs.removeValue(forKey: delivered.inputID)?(delivered)
        undelivered.remove(delivered.inputID)
        endDeliveryWaitsIfDelivered()
    }

    // MARK: - Mutators

    mutating func wait(forEvaluation id: UUID, _ finish: @escaping @MainActor (PageScriptEvaluated?) -> Void) {
        evaluations[id] = finish
    }

    mutating func wait(forInput id: UUID, _ finish: @escaping @MainActor (PageInputDelivered?) -> Void) {
        inputs[id] = finish
        undelivered.insert(id)
    }

    mutating func waitForDeliveries(id: UUID, _ finish: @escaping @MainActor () -> Void) {
        if undelivered.isEmpty { finish() } else { deliveryWaits[id] = finish }
    }

    mutating func cancelDeliveryWait(_ id: UUID) { deliveryWaits.removeValue(forKey: id) }

    mutating func expire(_ id: UUID) {
        evaluations.removeValue(forKey: id)?(nil)
        inputs.removeValue(forKey: id)?(nil)
    }

    mutating func refuse(_ id: UUID) {
        expire(id)
        undelivered.remove(id)
        endDeliveryWaitsIfDelivered()
    }

    mutating func end() {
        let (evals, ins) = (evaluations, inputs)
        (evaluations, inputs, undelivered) = ([:], [:], [])
        for finish in evals.values { finish(nil) }
        for finish in ins.values { finish(nil) }
        endDeliveryWaitsIfDelivered()
    }

    private mutating func endDeliveryWaitsIfDelivered() {
        guard undelivered.isEmpty, !deliveryWaits.isEmpty else { return }
        let waiting = deliveryWaits
        deliveryWaits = [:]
        for finish in waiting.values { finish() }
    }
}

import Foundation
import FoundationModels
import OhmAgentRuntime
import OhmCore

/// What a model is asked to write.
struct OhmVoicePrompt: Equatable, Sendable {
    let instructions: String
    let text: String
    var limit: Duration = .seconds(20)
}

/// What turns dictated words into the text a mode wants.
struct OhmVoiceEngine: Hashable, Identifiable, Sendable {
    // MARK: - Static Variables

    /// Rules on this Mac alone, with nothing to wait for.
    static let fast = OhmVoiceEngine(id: "fast", title: String(localized: "Fast, on this Mac"), write: nil)
    static let appleIntelligence = OhmVoiceEngine(
        id: "apple", title: String(localized: "Apple Intelligence, on this Mac"), write: askAppleIntelligence)
    /// The agent and model the person's chats start with, which can be a service on the internet.
    static let ask = OhmVoiceEngine(id: "ask", title: String(localized: "Your Ask model"), write: askDefaultAgent)
    static let all = [fast, appleIntelligence, ask]

    // MARK: - Variables

    let id: String
    let title: String
    /// Answers with nil when the model can't be asked or doesn't answer. Nil itself for an engine without a model.
    let write: (@Sendable (OhmVoicePrompt) async -> String?)?

    // MARK: - Actions - Finding

    static func named(_ id: String) -> OhmVoiceEngine { all.first { $0.id == id } ?? fast }

    static func == (first: Self, second: Self) -> Bool { first.id == second.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    // MARK: - Actions - Asking

    private static func askAppleIntelligence(_ prompt: OhmVoicePrompt) async -> String? {
        guard #available(macOS 26, *), FoundationModelsHarness.isAvailable else { return nil }
        return await answer(within: prompt.limit) {
            // Rewriting the person's own words is what these guardrails are for.
            let model = SystemLanguageModel(useCase: .general, guardrails: .permissiveContentTransformations)
            let session = LanguageModelSession(model: model, instructions: prompt.instructions)
            return try? await session.respond(to: prompt.text).content
        }
    }

    /// One request without tools, a folder, the browser or a saved session.
    private static func askDefaultAgent(_ prompt: OhmVoicePrompt) async -> String? {
        let found = await Task.detached(priority: .userInitiated) { () -> (DiscoveredHarness, String?)? in
            let settings = LocalProviderSettingsService()
            let snapshot = settings.latestSnapshot()
            let ready = snapshot.providers.filter(\.isReadyToRun)
            guard let provider = ready.first(where: { $0.id == snapshot.defaultProviderID }) ?? ready.first,
                let harness = settings.enabledHarnesses().first(where: { $0.providerID == provider.id })
            else { return nil }
            return (harness, provider.startingModel?.id)
        }.value
        guard let (harness, model) = found, !Task.isCancelled else { return nil }
        let transport = harness.makeTransport()
        let request = HarnessRequest(
            prompt: prompt.text, systemPrompt: prompt.instructions, model: model, reasoningEffort: .off,
            policyContext: AgentPolicyContext(trustDialMode: .look), forbidsTools: true)
        let text = await answer(within: prompt.limit) {
            for await event in await transport.start(request: request) {
                switch event {
                case .completed(let text): return text
                case .failed, .toolCallStarted, .approvalRequired: return nil
                default: continue
                }
            }
            return nil
        }
        await transport.stop()
        return text
    }

    private static func answer(
        within limit: Duration, _ ask: @escaping @Sendable () async -> String?
    ) async -> String? {
        let asking = Task(operation: ask)
        let timeout = Task {
            try await Task.sleep(for: limit)
            asking.cancel()
        }
        defer { timeout.cancel() }
        return await withTaskCancellationHandler {
            await asking.value
        } onCancel: {
            asking.cancel()
        }
    }
}

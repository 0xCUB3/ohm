import Foundation
import OhmCore

/// Names a chat with one tiny request to a coding agent the person is signed
/// in to on this Mac. The agent gets the start of the first exchange and
/// nothing else: no tools, no browser, no page, no project folder, and no
/// saved session.
public struct ChatTitleWriter: Sendable {
    // MARK: - Static Variables

    private static let attemptLimit: Duration = .seconds(12)

    // MARK: - Variables

    private let settings: LocalProviderSettingsService
    private let makeTransport: @Sendable (DiscoveredHarness) -> any HarnessTransport

    // MARK: - Initializers

    public init(
        settings: LocalProviderSettingsService,
        makeTransport: @escaping @Sendable (DiscoveredHarness) -> any HarnessTransport = { $0.makeTransport() }
    ) {
        self.settings = settings
        self.makeTransport = makeTransport
    }

    // MARK: - Actions

    /// A title for `request`'s chat, or nil when titles are off or no agent can write one. Asks the model the person
    /// chose for this Mac, or the one Automatic picks from what its agents list now, and at most one more.
    public func title(for request: ChatTitleRequest) async -> String? {
        let settings = settings
        guard !request.prompt.isEmpty else { return nil }
        let (harnesses, snapshot) = await Task.detached(priority: .utility) {
            (settings.enabledHarnesses(), settings.latestSnapshot())
        }.value
        let models = (snapshot.titleChoice ?? .automatic).candidates(
            from: snapshot.titleModels ?? [], for: request.providerID)
        for model in models where !Task.isCancelled {
            guard let harness = harnesses.first(where: { $0.providerID == model.providerID }) else { continue }
            if let title = await ask(harness, model: model.modelID, about: request).flatMap(ChatTitle.cleaned) {
                return title
            }
        }
        return nil
    }

    /// The agent's whole answer, or nil when it fails, reaches for a tool, or takes too long.
    private func ask(_ harness: DiscoveredHarness, model: String, about request: ChatTitleRequest) async -> String? {
        let transport = makeTransport(harness)
        let turn = HarnessRequest(
            prompt: Self.prompt(for: request), systemPrompt: AskPack.current[.chatTitle], model: model,
            reasoningEffort: .off, policyContext: AgentPolicyContext(trustDialMode: .look), forbidsTools: true)
        let answer = Task { () -> String? in
            for await event in await transport.start(request: turn) {
                switch event {
                case .completed(let text): return text
                case .failed, .toolCallStarted, .approvalRequired: return nil
                case .textDelta, .reasoningDelta, .modelResolved, .toolCallDetail, .toolCallFinished, .toolCallWork,
                    .toolCallOutput, .usage:
                    continue
                }
            }
            return nil
        }
        let limit = Task {
            try await Task.sleep(for: Self.attemptLimit)
            answer.cancel()
        }
        let text = await withTaskCancellationHandler {
            await answer.value
        } onCancel: {
            answer.cancel()
        }
        limit.cancel()
        await transport.stop()
        return text
    }

    private static func prompt(for request: ChatTitleRequest) -> String {
        func data(_ text: String) -> String {
            text.replacing("<", with: "‹").replacing(">", with: "›")
        }
        return """
            <chat>
            <message>\(data(request.prompt))</message>
            <reply>\(data(request.reply))</reply>
            </chat>
            """
    }
}

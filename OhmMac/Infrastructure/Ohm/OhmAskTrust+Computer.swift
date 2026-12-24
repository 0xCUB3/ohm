import OhmAgentRuntime

extension OhmAskTrust {
    // MARK: - Actions

    /// Whether what `request` asks goes on, waits for the person or is refused. Whether agents
    /// may use another Mac app is what they answered about that app.
    @MainActor
    func decision(on request: AgentApprovalRequest) -> OhmAskTrustDecision {
        guard let question = request.computer else {
            return decision(for: request.proposedAction, taint: request.scopeTaint, sourceOrigin: request.sourceOrigin)
        }
        return switch ComputerAppGrants.saved.decision(for: question, hasFullAccess: dial == .handsFree) {
        case .allow: .allow
        case .ask: question.subject == .use && permissions.asksNothing ? .allow : .ask
        case .refuse: .block
        }
    }
}

extension ComputerQuestion {
    // MARK: - Variables

    /// What an agent outside Ohm wants of the app, after its name.
    var agentPrompt: String {
        subject == .use ? String(localized: "Use \(app.name)") : prompt
    }

    /// What the person is asked about the app, in one sentence.
    var prompt: String {
        switch subject {
        case .permission(.accessibility): String(localized: "To use \(app.name), Ohm needs Accessibility.")
        case .permission(.screenRecording): String(localized: "To see \(app.name), Ohm needs Screen Recording.")
        case .use: String(localized: "Let Ask use \(app.name)?")
        }
    }
}

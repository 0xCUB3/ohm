import OhmAgentRuntime

extension OhmAskTrust {
    // MARK: - Actions

    /// Whether agents may use another Mac app according to the person's saved answer for that app.
    @MainActor
    func decision(on request: AgentApprovalRequest) -> OhmAskTrustDecision {
        guard let question = request.computer else { return .ask }
        return switch ComputerAppGrants.saved.decision(for: question, hasFullAccess: dial == .handsFree) {
        case .allow: .allow
        case .ask: .ask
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
        case .use: String(localized: "Let Agents use \(app.name)?")
        }
    }
}

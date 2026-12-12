using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// This device's agent preferences.
public sealed record GetAgentPreferences : Query<AgentPreferences> {
    #region Actions - Answering

    internal override AgentPreferences Answer(OhmApp app) => app.Device.Agents;

    #endregion
}

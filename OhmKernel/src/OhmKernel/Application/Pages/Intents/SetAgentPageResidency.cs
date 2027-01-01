using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Holds an agent's pages for one active turn or connection, or releases that hold.
/// The tabs still belong to the agent after the last hold ends.
public sealed record SetAgentPageResidency(Guid AgentId, Guid Token, bool Held) : PageIntent {
    #region Actions - Pages

    internal override void Apply(Pages pages, PageTurn turn) =>
        pages.SetAgentPageResidency(AgentId, Token, Held, turn);

    #endregion
}

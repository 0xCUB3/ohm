using OhmKernel.Application;
using OhmKernel.Domain;

namespace OhmKernel.Contracts;

/// Opens a tab, `TabId`, showing `Address` for the agent `AgentId` names, such
/// as an Ask chat, in the Space's agent tabs, after the ones there. It asks
/// nothing of any window: no window shows it, steps to it or counts it as
/// opened behind the tab it shows, and the person's own tabs keep their order.
/// A person keeps the tab with `MoveTab`, which makes it theirs. Refused with
/// `TabLimitReached` when the Space is full, and with `UnsupportedAddress` for
/// an address a page cannot load.
public sealed record OpenAgentTab(Guid WorkspaceId, Guid SpaceId, Guid TabId, Guid AgentId, string Address) : SessionIntent(WorkspaceId) {
    #region Actions - Session

    internal override SessionEdit? Edit(NativeSessionAuthority workspace, SessionTurn turn) {
        var space = workspace.Editable(turn.Basis, SpaceId);
        if (turn.Basis.Spaces.Any(candidate => candidate.Tabs.Any(tab => tab.Id == TabId)))
            throw new Rejected(new TabAlreadyExists(TabId));
        var edited = BrowserTabCollection.Restore(space);
        var content = new TabContent(Address, View: null, Title: null);
        edited.InsertTab(BrowserTab.Restore(workspace.NewTab(TabId, content, TabPlacement.Agent, turn.Now) with { AgentId = AgentId }), null);
        return new(turn.Basis.Replacing(edited.Capture(space)), Staging: null);
    }

    #endregion
}

using OhmKernel.Application;
using OhmKernel.Domain;

namespace OhmKernel.Contracts;

/// Closes every tab the agent `AgentId` opened, in every Space, for good: none
/// is archived. A tab the person made theirs is no longer among them. With
/// `KeepsShown`, a tab a window shows or remembers in another Space stays
/// open and belongs to the same agent until the person keeps it.
public sealed record CloseAgentTabs(Guid WorkspaceId, Guid WindowId, Guid AgentId, bool KeepsShown) : SessionIntent(WorkspaceId) {
    #region Actions - Routing

    internal override void Commit(OhmApp app, ChangeFeed changes) =>
        CommitDismissing(app, changes, WindowId,
            workspace => workspace.Current.Spaces.SelectMany(space => Closing(space, workspace)));

    #endregion

    #region Actions - Session

    internal override SessionEdit? Edit(NativeSessionAuthority workspace, SessionTurn turn) {
        var followUp = new WindowFollowUp(workspace.IssuingWindow(WindowId));
        var replaced = new List<SpaceState>();
        foreach (var space in turn.Basis.Spaces) {
            var closing = Closing(space, workspace).ToArray();
            if (closing.Length == 0) continue;
            var edited = BrowserTabCollection.Restore(space);
            var shown = followUp.Window?.Tab(space.Id);
            var next = edited.DismissTabs(closing, shown, null, turn.Now, ArchiveReason.Closed,
                ensureSelection: shown is { } id && closing.Contains(id));
            followUp.ShowTab(space.Id, next);
            replaced.Add(edited.Capture(space));
        }
        return replaced.Count == 0 ? null : new(turn.Basis.Replacing([.. replaced]), SyncStaging.Creation, followUp);
    }

    private IEnumerable<Guid> Closing(SpaceState space, NativeSessionAuthority workspace) =>
        space.Tabs.Where(IsAgents).Select(tab => tab.Id).Where(id => !KeepsShown || workspace.Device?.ShownTabs(WorkspaceId).Contains(id) != true);

    private bool IsAgents(TabState tab) => !tab.Placement.IsPersons && tab.AgentId == AgentId;

    #endregion
}

using OhmKernel.Application;
using OhmKernel.Domain;

namespace OhmKernel.Contracts;

/// Reopens an archived tab as an open tab of its Space and removes its entry
/// from the archive. The window that asked shows it, when that window is open
/// over the workspace.
public sealed record RestoreArchivedTab(Guid WorkspaceId, Guid WindowId, Guid SpaceId, Guid TabId) : SessionIntent(WorkspaceId) {
    #region Actions - Session

    /// Reopens the archived tab as an open tab, which the issuing window shows.
    internal override SessionEdit? Edit(NativeSessionAuthority workspace, SessionTurn turn) {
        var space = workspace.Editable(turn.Basis, SpaceId);
        int index = -1;
        for (int position = 0; position < space.ArchivedTabs.Count; position++)
            if (space.ArchivedTabs[position].Tab.Id == TabId) {
                index = position;
                break;
            }
        if (index < 0) throw new Rejected(new UnknownArchivedTab(TabId));
        if (turn.Basis.Spaces.Any(candidate => candidate.Tabs.Any(tab => tab.Id == TabId)))
            throw new Rejected(new TabAlreadyExists(TabId));
        var remaining = space with { ArchivedTabs = [.. space.ArchivedTabs.Where((_, position) => position != index)] };
        var edited = BrowserTabCollection.Restore(remaining);
        var restored = edited.RestoreArchived(space.ArchivedTabs[index].Tab, turn.Now);
        var followUp = new WindowFollowUp(workspace.IssuingWindow(WindowId)).ShowTab(space.Id, restored.Id);
        return new(turn.Basis.Replacing(edited.Capture(remaining)), SyncStaging.Creation, followUp,
            SessionTabEvents.None.Opening(WindowId, space.Id, restored.Id));
    }

    #endregion
}

using OhmKernel.Application;
using OhmKernel.Domain;

namespace OhmKernel.Contracts;

/// Closes saved or pinned tabs together, as a folder's header closes the
/// loaded tabs it holds: each keeps its place and puts its page away, back at
/// its saved address when the app's preferences say so for its section, as
/// `CloseTab` closes one. A window that showed one of them returns to the
/// latest tab it showed before outside them and their splits, so none of
/// them comes back as the next closes, passing over any whose page is not
/// loaded, and shows none when no such tab is left: putting pages away never
/// loads another. A tab that is not saved or pinned, or that the Space no
/// longer holds, is passed over.
public sealed record PutAwayTabs(Guid WorkspaceId, Guid WindowId, Guid SpaceId, IReadOnlyList<Guid> TabIds) : SessionIntent(WorkspaceId) {
    #region Actions - Routing

    internal override void Commit(OhmApp app, ChangeFeed changes) =>
        CommitDismissing(app, changes, WindowId, workspace => Closing(workspace.Editable(workspace.Current, SpaceId)).Select(tab => tab.Id));

    #endregion

    #region Actions - Session

    internal override SessionEdit? Edit(NativeSessionAuthority workspace, SessionTurn turn) {
        var space = workspace.Editable(turn.Basis, SpaceId);
        var closing = Closing(space).ToList();
        if (closing.Count == 0) return null;
        var edited = BrowserTabCollection.Restore(space);
        var followUp = new WindowFollowUp(workspace.IssuingWindow(WindowId));
        var shown = followUp.Window?.Tab(space.Id);
        var ids = closing.Select(tab => tab.Id).ToHashSet();
        var splits = closing.Select(tab => tab.SplitGroupId).OfType<Guid>().ToHashSet();
        var ready = space.ShownWithoutLoading(turn.Pages?.LoadedTabs(workspace.WorkspaceId, WindowId));
        var fallback = followUp.FallbackAfterDismissing(space.Id, ids, space.Tabs
            .Where(candidate => !ids.Contains(candidate.Id) && ready.Contains(candidate.Id)
                && (candidate.SplitGroupId is not { } split || !splits.Contains(split)))
            .Select(candidate => candidate.Id).ToHashSet());
        var selected = shown;
        List<SessionPagePutAway> putAways = [];
        List<SessionSavedImage> savedImages = [];
        foreach (var tab in closing) {
            var returns = workspace.ClosePolicy(turn.Basis, tab.Placement) == SavedTabClosePolicy.ReturnToSavedUrl
                && (tab.SavedUrl ?? tab.Url) is not null;
            if (returns && tab.ReturnRestoresImage)
                savedImages.Add(new(tab.Id, TabSavedImageChange.Restore, tab.SavedFaviconUrl));
            selected = edited.CloseDurable(tab.Id, selected, fallback, returns);
            putAways.Add(new(WindowId, space.Id, tab.Id, KeepsState: !returns));
        }
        followUp.ShowTab(space.Id, selected);
        var events = SessionTabEvents.None with { PutAways = putAways, SavedImages = savedImages };
        return new(turn.Basis.Replacing(edited.Capture(space)), SyncStaging.Creation, followUp, events);
    }

    private IEnumerable<TabState> Closing(SpaceState space) => space.Tabs.Where(tab => TabIds.Contains(tab.Id) && tab.Placement.IsDurable);

    #endregion
}

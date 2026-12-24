using OhmKernel.Application;
using OhmKernel.Domain;

namespace OhmKernel.Contracts;

/// Archives the open tabs of a Space and keeps its saved and pinned tabs. With
/// `KeepsShownTab`, the open tab the window that asked shows there stays too,
/// with the rest of its split. The window that asked shows the tab it showed
/// there when that tab stays, or the one its Space falls back to. The
/// workspace remembers the clear as `ClearId`, which `RestoreClearedTabs`
/// takes back. Refused with `NoCurrentTabs` when the Space has no open tab to
/// archive.
public sealed record ClearCurrentTabs(Guid WorkspaceId, Guid WindowId, Guid SpaceId, Guid ClearId, bool KeepsShownTab = false)
    : SessionIntent(WorkspaceId) {
    #region Actions - Routing

    internal override void Commit(OhmApp app, ChangeFeed changes) =>
        CommitDismissing(app, changes, WindowId,
            workspace => Cleared(workspace.Editable(workspace.Current, SpaceId).Tabs,
                workspace.IssuingWindow(WindowId)?.Tab(SpaceId), KeepsShownTab), new OfferClearUndo(SpaceId, ClearId));

    #endregion

    #region Actions - Session

    /// Archives the Space's open tabs, but for the shown one when it is kept.
    /// The issuing window shows the tab it showed there when that tab stays,
    /// or the one the Space falls back to. The Space as it stood is
    /// remembered with the clear.
    internal override SessionEdit? Edit(NativeSessionAuthority workspace, SessionTurn turn) {
        var space = workspace.Editable(turn.Basis, SpaceId);
        var edited = BrowserTabCollection.Restore(space);
        var followUp = new WindowFollowUp(workspace.IssuingWindow(WindowId));
        var shown = followUp.Window?.Tab(space.Id);
        var open = Cleared(edited.TabStates, shown, KeepsShownTab);
        if (open.Length == 0) throw new Rejected(new NoCurrentTabs(space.Id));
        var selected = edited.DismissTabs(open, shown, null, turn.Now, ArchiveReason.Closed, ensureSelection: true);
        edited.PruneSplitMetadata();
        followUp.ShowTab(space.Id, selected);
        return new(turn.Basis.Replacing(edited.Capture(space)), SyncStaging.Creation, followUp,
            Clears: new(ClearId, space, open.ToHashSet(), shown));
    }

    /// The open tabs of `tabs` clearing archives, in order: every one, or
    /// with `keepsShownTab`, all but `shown` and the rest of its split. The
    /// commit and the `ClearedTabs` query read it here, and a window's
    /// `ShownCards.CanClearOthers` reads `Clearing` too, so none of them can
    /// disagree.
    internal static Guid[] Cleared(IReadOnlyList<TabState> tabs, Guid? shown, bool keepsShownTab) =>
        [.. Clearing(tabs, shown, keepsShownTab)];

    /// Whether Clear Other Tabs, offered in `space` while a window shows
    /// `shown` there, has a tab to archive: the Space's open tabs list a tab
    /// to offer it beside, and clearing them keeping the shown tab takes one
    /// away. A Start Page counts among the tabs it takes, as it does when it
    /// clears, but lists no row of its own.
    internal static bool ClearsOthers(SpaceState space, Guid shown) =>
        space.Sidebar.Lists.Any(list => list.FolderId is null && list.Section == TabPlacement.Current && list.TabCount > 0)
        && Clearing(space.Tabs, shown, keepsShownTab: true).Any();

    /// The open tabs of `tabs` clearing archives, as `Cleared` lists them,
    /// read one at a time so a caller that asks whether there is one stops at
    /// the first.
    private static IEnumerable<Guid> Clearing(IReadOnlyList<TabState> tabs, Guid? shown, bool keepsShownTab) {
        var (first, last) = Kept(tabs, shown, keepsShownTab);
        for (int at = 0; at < tabs.Count; at++)
            if (tabs[at].Placement == TabPlacement.Current && (at < first || at > last)) yield return tabs[at].Id;
    }

    /// Where the tabs a clear keeps start and end in `tabs`: with
    /// `keepsShownTab`, `shown` and the rest of its split, its split runs read
    /// as a restored Space repairs them; or none, as (-1, -1).
    private static (int First, int Last) Kept(IReadOnlyList<TabState> tabs, Guid? shown, bool keepsShownTab) {
        int index = -1;
        if (keepsShownTab && shown is { } id)
            for (int at = 0; at < tabs.Count && index < 0; at++)
                if (tabs[at].Id == id) index = at;
        if (index < 0) return (-1, -1);
        // Repair only ever takes a tab out of its split, so a tab in none keeps itself alone.
        if (tabs[index].SplitGroupId is null) return (index, index);
        var groups = SplitMember.Repair([.. tabs.Select(tab => new SplitMember(tab.SplitGroupId, tab.Placement, tab.FolderId))]);
        return BrowserTabCollection.SplitRun(groups, index, group => group);
    }

    #endregion
}

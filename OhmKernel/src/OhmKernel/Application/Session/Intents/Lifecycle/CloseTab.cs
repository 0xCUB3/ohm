using OhmKernel.Application;
using OhmKernel.Domain;

namespace OhmKernel.Contracts;

/// Closes a tab the way its section closes one: an open tab is archived, and
/// a saved or pinned tab keeps its place and only puts its page away, back at
/// its saved address when the app's preferences say so for its section.
/// Either way a window that showed the tab never loads another to show next.
/// It shows `ReturnTabId`, as a tab going back past its first page returns
/// to the tab that opened it; else the nearest tab it opened behind the
/// closed one and has not shown yet, and those then count as opened behind
/// the tab it showed before; else, for a tab it opened behind the tab it
/// showed before it, the nearest tab opened behind that one too that it has
/// not shown yet; else the tabs it showed before, newest first. Each tab it
/// shows must be one its Space holds and it shows without loading a page,
/// and the window passes over any other; with none left it shows no tab,
/// but for a closed card of a split, which turns to another card. Putting a
/// page away passes over the tab's split, whose other members would present
/// it again. Refused with `LastStartPage` for the Start Page when it is its
/// Space's only tab, which leaves only the window to close.
public sealed record CloseTab(Guid WorkspaceId, Guid WindowId, Guid SpaceId, Guid TabId, Guid? ReturnTabId = null)
    : SessionIntent(WorkspaceId) {
    #region Actions - Routing

    internal override void Commit(OhmApp app, ChangeFeed changes) =>
        CommitDismissing(app, changes, WindowId, _ => [TabId]);

    #endregion

    #region Actions - Session

    /// Closes the tab the way its section closes one: a saved or pinned tab
    /// puts its page away, and an open tab is archived. A window that showed
    /// the tab shows the one `Fallback` picks among the tabs it shows without
    /// loading a page. A page put away keeps what brings it back unless the
    /// tab returns to its saved address, and the window that asked lets it
    /// go. A tab returning from another page wears its saved page's image
    /// again.
    internal override SessionEdit? Edit(NativeSessionAuthority workspace, SessionTurn turn) {
        var space = workspace.Editable(turn.Basis, SpaceId);
        var edited = BrowserTabCollection.Restore(space);
        var tab = edited.Tab(TabId);
        var action = TabDismissalAction.Of(tab.Placement, tab.Content.IsStartPage, space.Tabs.Count);
        if (action.ClosesWindow) throw new Rejected(new LastStartPage(tab.Id));
        var followUp = new WindowFollowUp(workspace.IssuingWindow(WindowId));
        var shown = followUp.Window?.Tab(space.Id);
        var group = tab.SplitGroupId;
        var loaded = space.ShownWithoutLoading(turn.Pages?.LoadedTabs(workspace.WorkspaceId, WindowId));
        var cards = space.Tabs.Where(candidate => group is not null && candidate.SplitGroupId == group && candidate.Id != tab.Id)
            .Select(candidate => candidate.Id).Where(loaded.Contains).ToHashSet();
        var ready = loaded.Where(id => id != tab.Id && !(action.KeepsTab && cards.Contains(id))).ToHashSet();
        var fallback = Fallback(followUp, space, ready, action.KeepsTab ? new HashSet<Guid>() : cards, walksOpened: group is null);
        Guid? selected;
        SessionTabEvents? events = null;
        if (action.KeepsTab) {
            var returns = workspace.ClosePolicy(turn.Basis, tab.Placement) == SavedTabClosePolicy.ReturnToSavedUrl
                && (tab.SavedUrl ?? tab.Url) is not null;
            var restoresImage = returns && tab.State.ReturnRestoresImage;
            selected = edited.CloseDurable(tab.Id, shown, fallback, returns);
            events = SessionTabEvents.None with {
                PutAways = [new(WindowId, space.Id, tab.Id, KeepsState: !returns)],
                SavedImages = restoresImage ? [new(tab.Id, TabSavedImageChange.Restore, tab.State.SavedFaviconUrl)] : null
            };
        } else {
            selected = edited.DismissTabs([tab.Id], shown, fallback, turn.Now, ArchiveReason.Closed, ensureSelection: false);
            edited.PruneSplitMetadata();
        }
        followUp.ShowTab(space.Id, selected);
        return new(turn.Basis.Replacing(edited.Capture(space)), SyncStaging.Creation, followUp, events);
    }

    /// The tab a window that showed the closed tab shows next among `ready`,
    /// the tabs it shows without loading a page: `ReturnTabId` when it is
    /// one; else, when `walksOpened`, the nearest tab in the sidebar the
    /// window opened behind the closed one and has not shown yet, handing the
    /// tabs opened behind it to the tab it showed before, or to none, so
    /// closing them walks the rest before going back; else, when
    /// `walksOpened` and the tab it showed before is the one it opened the
    /// closed one behind, loaded or not, the nearest tab it opened behind
    /// that tab too and has not shown yet; else the latest tab it showed
    /// before among `ready`, past any that is not; else the nearest of
    /// `cards`, the other cards of the closed card's split. None otherwise,
    /// and for a window that did not show it.
    private Guid? Fallback(WindowFollowUp followUp, SpaceState space, IReadOnlySet<Guid> ready, IReadOnlySet<Guid> cards,
        bool walksOpened) {
        var history = followUp.ShownBeforeDismissing(space.Id, TabId);
        if (followUp.Window?.Tab(space.Id) != TabId) return null;
        var held = space.Tabs.Select(tab => tab.Id).ToHashSet();
        var previous = history.Where(held.Contains).Cast<Guid?>().FirstOrDefault();
        var before = history.Where(ready.Contains).Cast<Guid?>().FirstOrDefault();
        if (ReturnTabId is { } returning && ready.Contains(returning)) return returning;
        if (!walksOpened) return before ?? space.Neighbor(TabId, cards);
        if (followUp.UnvisitedBehind(space.Id, TabId, ready) is { Count: > 0 } opened
            && space.Neighbor(TabId, opened) is { } nearest) {
            followUp.HandOver(space.Id, TabId, previous);
            return nearest;
        }
        if (followUp.UnvisitedSiblings(space.Id, TabId, previous, ready) is { Count: > 0 } siblings
            && space.Neighbor(TabId, siblings) is { } sibling) return sibling;
        return before;
    }

    #endregion
}

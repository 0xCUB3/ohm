using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// What a window's sidebar selection holds once a row that acted on it is
/// done, as the Mac's `BrowserTabReselection` says: nothing, when the picks
/// left the list; the copies the row made; or the same picks, a copy standing
/// in for each tab the row copied. The selection is the window's, so the core
/// asks the platform to select it, naming the selection's revision the
/// choice came from so a selection the person changed since stays theirs.
internal sealed class SidebarReselection {
    #region Static Variables

    /// Nothing: the selected tabs left the window's list.
    internal static readonly SidebarReselection Cleared = new((spaceId, _, _, revision) =>
        new ClearSidebarSelection(spaceId, revision));

    /// The copies the row made, in the order it made them.
    internal static readonly SidebarReselection Copies = new((spaceId, _, copies, revision) =>
        new ReselectSidebarItems(spaceId, [.. copies.Select(copy => copy.CopyTabId)], [], revision));

    /// The tabs and folders picked, a copy standing in for each tab the row
    /// copied.
    internal static readonly SidebarReselection Items = new((spaceId, selection, copies, revision) => {
        var copyOf = copies.ToDictionary(copy => copy.SourceTabId, copy => copy.CopyTabId);
        return new ReselectSidebarItems(spaceId, [.. selection.TabIds.Select(tabId => copyOf.GetValueOrDefault(tabId, tabId))],
            selection.FolderIds, revision);
    });

    #endregion

    #region Variables

    /// What to ask the platform to select in a Space, given the picks, the
    /// copies the row made, and the selection's revision.
    private readonly Func<Guid, TabSelection, IReadOnlyList<TabCopied>, int?, PlatformAction> selecting;

    #endregion

    #region Constructors

    private SidebarReselection(Func<Guid, TabSelection, IReadOnlyList<TabCopied>, int?, PlatformAction> selecting) =>
        this.selecting = selecting;

    #endregion

    #region Actions - Selecting

    /// Asks the platform to select what this leaves of `subject`'s picks,
    /// from the copies of its workspace's tabs `turn` published since
    /// `before`.
    internal void Apply(MenuTurn turn, SelectionMenuSubject subject, MenuTurnMark before) {
        IReadOnlyList<TabCopied> copies = [.. turn.ChangesSince(before).OfType<TabCopied>()
            .Where(copy => copy.WorkspaceId == subject.WorkspaceId)];
        turn.Request(selecting(subject.SpaceId, subject.Selection, copies, turn.Context.SelectionRevision));
    }

    #endregion
}

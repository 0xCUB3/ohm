using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// The multi-card split currently holding the shown tab in a command turn,
/// owning card focus cycling and card reordering along its member list.
internal sealed class ShownSplit {
    #region Variables

    private readonly Guid spaceId;
    private readonly Guid focusedTabId;
    private readonly IReadOnlyList<Guid> cards;
    private readonly int focusedIndex;

    #endregion

    #region Constructors

    private ShownSplit(Guid spaceId, Guid focusedTabId, IReadOnlyList<Guid> cards, int focusedIndex) {
        this.spaceId = spaceId;
        this.focusedTabId = focusedTabId;
        this.cards = cards;
        this.focusedIndex = focusedIndex;
    }

    #endregion

    #region Actions - Lookup

    /// The split holding the shown tab in `run`, or null when the shown tab is
    /// not part of a multi-card split.
    internal static ShownSplit? Of(CommandExecution run) {
        if (run.ShownSpace is not { } space || run.ShownTab is not { } tab) return null;
        foreach (var list in space.Sidebar.Lists) {
            foreach (var row in list.Rows) {
                if (!row.Kind.GroupsTabs) continue;
                int index = IndexOf(row.Members, tab.Id);
                if (index >= 0 && row.Members.Count >= 2) return new(space.Id, tab.Id, row.Members, index);
            }
        }
        return null;
    }

    #endregion

    #region Actions - Split Cards

    /// Moves focus one card in `direction`, wrapping at both ends of the split.
    internal void Focus(AdjacentDirection direction, CommandExecution run) {
        if (run.Window is not { } window) return;
        run.CommitWindow(new ShowTab(window.Id, spaceId, cards[direction.From(focusedIndex, cards.Count)]));
    }

    /// Slides the focused card by `offset` slots along the split when a slot
    /// exists there.
    internal void Move(int offset, CommandExecution run) {
        if (run.Workspace is not { } workspace) return;
        if (!InterfaceLayoutDirection.CanStep(focusedIndex, cards.Count, offset)) return;
        run.TryCommit(new StepSplitMember(workspace.WorkspaceId, spaceId, focusedTabId, offset));
    }

    private static int IndexOf(IReadOnlyList<Guid> members, Guid tabId) {
        for (int index = 0; index < members.Count; index++) {
            if (members[index] == tabId) return index;
        }
        return -1;
    }

    #endregion
}

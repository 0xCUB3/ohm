using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// A page of the history of the page `PageId` chosen from its back or
/// forward menu, which the page then goes to.
public sealed record HistoryEntryChoice(Guid PageId, Guid EntryId) : MenuChoice {
    #region Actions - Choosing

    internal override void Perform(MenuTurn turn) {
        if (turn.App.Pages.Hosted(PageId) is not null) turn.Commit(new ShowHistoryEntry(PageId, EntryId));
    }

    #endregion
}

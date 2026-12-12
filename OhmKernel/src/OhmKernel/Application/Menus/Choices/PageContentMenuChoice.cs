using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// A row `Action` of Ohm's in the context menu of the page `PageId`, opened
/// on the link `LinkUrl` and the selection `SelectionText`.
public sealed record PageContentMenuChoice(Guid PageId, string? LinkUrl, string? SelectionText, PageContentMenuAction Action)
    : MenuChoice {
    #region Actions - Choosing

    /// Runs the row while the page, in the window that chose it, still offers
    /// it for the same link and selection.
    internal override void Perform(MenuTurn turn) {
        if (PageContentMenuSubject.Of(turn.App, turn.WindowId, PageId, LinkUrl, SelectionText) is { } subject)
            Action.Run(subject, turn);
    }

    #endregion
}

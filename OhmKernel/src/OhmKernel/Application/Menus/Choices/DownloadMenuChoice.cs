using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// A download menu's row `Action` chosen for the download `DownloadId` of a
/// Space.
public sealed record DownloadMenuChoice(Guid WorkspaceId, Guid SpaceId, Guid DownloadId, DownloadRowAction Action) : MenuChoice {
    #region Actions - Choosing

    internal override void Perform(MenuTurn turn) {
        if (DownloadMenuSubject.Of(turn.App, WorkspaceId, turn.WindowId, SpaceId, DownloadId) is { } subject)
            Action.Run(subject.Download, turn);
    }

    #endregion
}

using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// A place `Destination` chosen for the file of the download `DownloadId` of
/// a Space, which the platform takes it to.
public sealed record DownloadDestinationChoice(Guid WorkspaceId, Guid SpaceId, Guid DownloadId, DownloadDestination Destination)
    : MenuChoice {
    #region Actions - Choosing

    internal override void Perform(MenuTurn turn) {
        if (DownloadMenuSubject.Of(turn.App, WorkspaceId, turn.WindowId, SpaceId, DownloadId) is { } subject)
            Destination.Run(subject, turn);
    }

    #endregion
}

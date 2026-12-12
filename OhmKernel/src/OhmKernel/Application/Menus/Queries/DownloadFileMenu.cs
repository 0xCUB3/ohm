using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The menu of a finished download's own button in the Downloads list of the
/// Space `SpaceId`, as the Mac's `BrowserDownloadFinishedAction` lists it:
/// where the file can go on this platform, in the platform's order. A locked
/// Space, a download that is gone or another profile's, or one whose file is
/// not saved yet, answers no rows.
public sealed record DownloadFileMenu(Guid WorkspaceId, Guid WindowId, Guid SpaceId, Guid DownloadId) : Query<MenuAnswer> {
    #region Actions - Answering

    internal override MenuAnswer Answer(OhmApp app) {
        if (DownloadMenuSubject.Of(app, WorkspaceId, WindowId, SpaceId, DownloadId) is not { } subject) return new([]);
        var destinations = DownloadDestination.Offered(subject.Download, subject.Scope.Platform);
        return new MenuBuilder()
            .Add(destinations.Select(destination => destination.Row(subject)))
            .Build();
    }

    #endregion
}

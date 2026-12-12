using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The context menu of a download's row in the Downloads list of the Space
/// `SpaceId`, offering what the row's own controls offer, in the order the
/// Mac's `BrowserUtilityDownloadRow` lays them out: where a finished file can
/// go on this platform, then pause or recovery and the phase's own action,
/// then removing the record. A locked Space, or a download that is gone or
/// another profile's, answers no rows.
public sealed record DownloadRowMenu(Guid WorkspaceId, Guid WindowId, Guid SpaceId, Guid DownloadId) : Query<MenuAnswer> {
    #region Actions - Answering

    internal override MenuAnswer Answer(OhmApp app) {
        if (DownloadMenuSubject.Of(app, WorkspaceId, WindowId, SpaceId, DownloadId) is not { } subject) return new([]);
        var destinations = DownloadDestination.Offered(subject.Download, subject.Scope.Platform);
        var actions = DownloadRowAction.MenuActions(subject.Download);
        return new MenuBuilder()
            .Add(destinations.Select(destination => destination.Row(subject)))
            .Separator()
            .Add(actions.Where(action => !action.IsDestructive).Select(action => action.Row(subject)))
            .Separator()
            .Add(actions.Where(action => action.IsDestructive).Select(action => action.Row(subject)))
            .Build();
    }

    #endregion
}

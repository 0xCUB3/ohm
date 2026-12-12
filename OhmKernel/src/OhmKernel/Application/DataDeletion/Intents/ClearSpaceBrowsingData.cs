using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Clears what the Space `SpaceId` browsed within `Range`, by category, as the
/// Mac's `BrowserClearBrowsingDataSection` clears it: the Space's history,
/// which its group shares, where a category clears history
/// (`ClearHistory`), then what every engine keeps for the Space's profile
/// (`DeleteBrowsingData` under `RequestId`, which ends with `DataDeleted`).
/// Other Spaces, passwords, extensions, downloads and permissions stay.
/// Refused before anything is cleared with `UnknownSpace`, `SpaceLocked`, or
/// whatever the history's clearing is refused with.
public sealed record ClearSpaceBrowsingData(Guid WorkspaceId, Guid SpaceId, Guid RequestId, BrowsingDataRange Range,
    IReadOnlyList<BrowsingDataCategory> Categories) : Intent {
    #region Actions - Routing

    internal override IReadOnlyList<Change> Route(OhmApp app) => app.Turn(changes => {
        var workspace = app.Device.Workspace(WorkspaceId);
        var space = workspace.Current.Space(SpaceId) ?? throw new Rejected(new UnknownSpace(SpaceId));
        var deletion = new DeleteBrowsingData(RequestId, space.ProfileId, workspace.Kind.IsPrivate, Range, Categories);
        deletion.Guard(app.Device);
        if (Categories.Any(category => category.ClearsHistory)) new ClearHistory(WorkspaceId, SpaceId, Range).Commit(app, changes);
        app.DataDeletions.Handle(deletion, changes, app.Issue);
    });

    #endregion
}

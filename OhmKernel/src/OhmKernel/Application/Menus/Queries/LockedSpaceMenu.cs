using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The Switch Space menu of a locked Space's view in the window `WindowId`,
/// as the Mac's `BrowserSpaceAccessView` lists it: every other Space the
/// window may show.
public sealed record LockedSpaceMenu(Guid WorkspaceId, Guid WindowId, Guid SpaceId) : Query<MenuAnswer> {
    #region Actions - Answering

    internal override MenuAnswer Answer(OhmApp app) =>
        new MenuBuilder().Add(SwitchSpaceChoice.Rows(app, WorkspaceId, SpaceId)).Build();

    #endregion
}

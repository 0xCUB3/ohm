using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The menu of the Common Lists button of the Space `SpaceId`, as the Mac's
/// `BrowserSpaceSwitcherCommonListsButton` offers it: every list the button
/// can open, the one it opens (`Chosen`) checked. A locked Space answers no
/// rows.
public sealed record UtilitySurfaceMenu(Guid WorkspaceId, Guid WindowId, Guid SpaceId, UtilitySurface Chosen) : Query<MenuAnswer> {
    #region Actions - Answering

    internal override MenuAnswer Answer(OhmApp app) {
        if (MenuSpace.Unlocked(app, WorkspaceId, WindowId, SpaceId) is not { } scope) return new([]);
        return new MenuBuilder()
            .Add(UtilitySurface.All.Select(surface => surface.ChooserRow(scope, Chosen)))
            .Build();
    }

    #endregion
}

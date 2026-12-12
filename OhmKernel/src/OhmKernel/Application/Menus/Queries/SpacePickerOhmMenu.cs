using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The menu of a Space's ohm in the sidebar's Space switcher, as the Mac's
/// `OhmSpaceIconPicker` lays it out: moving the Space left or right in the
/// workspace's order. Empty when there are fewer than two staying Spaces.
public sealed record SpacePickerOhmMenu(Guid WorkspaceId, Guid? WindowId, Guid SpaceId) : Query<MenuAnswer> {
    #region Actions - Answering

    internal override MenuAnswer Answer(OhmApp app) {
        if (MenuSpace.Kept(app, WorkspaceId, WindowId, SpaceId) is not { } scope || scope.Session.StayingSpaces.Count < 2)
            return new([]);
        return new MenuBuilder()
            .Add(SpaceMenuAction.MovePickerLeft.Row(scope))
            .Add(SpaceMenuAction.MovePickerRight.Row(scope))
            .Build();
    }

    #endregion
}

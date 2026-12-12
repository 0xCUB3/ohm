using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The centre of an open tab `TabId` to make a new folder around.
public sealed record SidebarTabCentre(Guid TabId) : SidebarLandingPlace {
    #region Actions - Dropping

    internal override SidebarDrop Drop(PlaceSidebarLift placement, NativeSessionAuthority workspace, SessionTurn turn) =>
        new DropAroundTab(placement.WorkspaceId, placement.WindowId, placement.SpaceId, placement.Selection, TabId);

    #endregion
}

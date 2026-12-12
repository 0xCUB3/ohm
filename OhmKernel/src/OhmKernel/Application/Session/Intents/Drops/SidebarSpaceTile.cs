using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Another Space's tile `SpaceId` to receive the lift.
public sealed record SidebarSpaceTile(Guid SpaceId) : SidebarLandingPlace {
    #region Actions - Dropping

    internal override SidebarDrop Drop(PlaceSidebarLift placement, NativeSessionAuthority workspace, SessionTurn turn) =>
        new DropOnSpace(placement.WorkspaceId, placement.WindowId, placement.SpaceId, placement.Selection, SpaceId);

    #endregion
}

using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Places a prepared sidebar lift at `Destination` after checking its selection
/// and destination on the same basis as the resulting drop edit.
public sealed record PlaceSidebarLift(Guid WorkspaceId, Guid WindowId, Guid SpaceId, TabSelection Selection,
    SidebarLandingPlace Destination) : SessionIntent(WorkspaceId) {
    #region Actions - Session

    internal override SessionEdit? Edit(NativeSessionAuthority workspace, SessionTurn turn) {
        ArgumentNullException.ThrowIfNull(Selection);
        ArgumentNullException.ThrowIfNull(Destination);
        return Destination.Drop(this, workspace, turn).Edit(workspace, turn);
    }

    #endregion
}

using OhmKernel.Application;
using OhmKernel.Domain;

namespace OhmKernel.Contracts;

/// Starts deleting a primary Space together with every staying Sub-Space in its
/// group, and saves that before returning. Each Sub-Space is recorded first to
/// erase its own unused profile, then the primary to erase the group's shared
/// session profile (and its own if distinct). Every Space and its profiles stay
/// untouched until `FinishDeletingSpace` removes each one after its data has
/// been erased. At least one staying Space outside the group must remain. The
/// window that asked moves to the first Space that stays when it showed any
/// leaving Space.
public sealed record BeginDeletingSpaceGroup(Guid WorkspaceId, Guid WindowId, Guid SpaceId)
    : SessionIntent(WorkspaceId) {
    #region Actions - Session

    /// Records the pending deletions for the primary and its staying Sub-Spaces.
    internal override SessionEdit? Edit(NativeSessionAuthority workspace, SessionTurn turn) {
        workspace.RequireOwnedSpaces();
        var basis = turn.Basis;
        var space = basis.KnownSpace(SpaceId);
        if (basis.PendingDeletion(space.Id) is not null)
            return new(basis, SyncStaging.Withdrawal);
        IReadOnlyList<SpaceState> subSpaces = space.PrimaryId is null && basis.GroupOf(space.Id) is { } group
            ? group.SubSpaces : [];
        List<SpaceState> leaving = [.. subSpaces, space];
        SessionState.RequireRemovable(basis.StayingSpaces.Count - leaving.Count + 1);
        var leavingIds = leaving.Select(member => member.Id).ToHashSet();
        var added = new List<SpaceDeletionState>(leaving.Count);
        for (int index = 0; index < leaving.Count; index++) {
            var member = leaving[index];
            var alsoLeaving = index == leaving.Count - 1 ? leavingIds : null;
            added.Add(basis.Deleting(member, turn.Ids.Next(), alsoLeaving));
        }
        var next = basis with { SpaceDeletions = [.. basis.SpaceDeletions, .. added] };
        var followUp = new WindowFollowUp(workspace.IssuingWindow(WindowId));
        if (followUp.Window?.ShownSpaceId is { } shown && leavingIds.Contains(shown))
            followUp.ShowSpace(next.Spaces.First(candidate => next.PendingDeletion(candidate.Id) is null).Id);
        return new(next, SyncStaging.Withdrawal, followUp);
    }

    #endregion
}

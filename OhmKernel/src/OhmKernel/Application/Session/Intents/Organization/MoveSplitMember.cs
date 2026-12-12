using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Moves a tab to member `Index` of its split, clamped to the split's members.
/// A drag supplies the group and ordered members it measured. If either has
/// changed, the drop is refused with `SelectionChanged`.
public sealed record MoveSplitMember(Guid WorkspaceId, Guid SpaceId, Guid TabId, int Index,
    Guid? ExpectedGroupId = null, IReadOnlyList<Guid>? ExpectedMembers = null) : SessionIntent(WorkspaceId) {
    #region Actions - Session

    internal override SessionEdit? Edit(NativeSessionAuthority workspace, SessionTurn turn) =>
        workspace.Organizing(turn.Basis, SpaceId, SyncStaging.Edit, edited => {
            if (ExpectedGroupId is { } group && edited.Tab(TabId).SplitGroupId != group
                || ExpectedMembers is { } members && !edited.SplitMembers(TabId).Select(tab => tab.Id).SequenceEqual(members))
                throw new Rejected(new SelectionChanged());
            edited.MoveSplitMember(TabId, Index, turn.Now);
        });

    #endregion
}

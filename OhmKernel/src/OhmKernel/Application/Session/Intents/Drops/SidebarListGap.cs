using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// A list gap before the published row `BeforeRowId` in `FolderId` (or the top
/// level of `Section` when `FolderId` is null), or at the list's end when
/// `BeforeRowId` is absent. Refused with `InvalidFolderPlacement` when the
/// list or row is gone.
public sealed record SidebarListGap(TabPlacement Section, Guid? FolderId, Guid? BeforeRowId) : SidebarLandingPlace {
    #region Actions - Dropping

    internal override SidebarDrop Drop(PlaceSidebarLift placement, NativeSessionAuthority workspace, SessionTurn turn) {
        if (workspace.IssuingWindow(placement.WindowId)?.ShownSpaceId != placement.SpaceId)
            throw new Rejected(new SelectionChanged());
        var space = workspace.Editable(turn.Basis, placement.SpaceId);
        var list = space.Sidebar.Lists.FirstOrDefault(candidate => candidate.Section == Section
            && candidate.FolderId == FolderId) ?? throw new Rejected(new InvalidFolderPlacement());
        if (BeforeRowId is not { } id) {
            return new DropIntoList(placement.WorkspaceId, placement.WindowId, placement.SpaceId,
                placement.Selection, Section, FolderId, BeforeTabId: null, BeforeFolderId: null);
        }

        var row = list.Rows.FirstOrDefault(candidate => candidate.Id == id)
            ?? throw new Rejected(new InvalidFolderPlacement());
        var lifted = placement.Selection.MemberTabIds.ToHashSet();
        Guid? beforeTab = row.Kind.OpensList
            ? null
            : row.Members.Cast<Guid?>().FirstOrDefault(member => !lifted.Contains(member!.Value)) ?? row.Members[0];
        return new DropIntoList(placement.WorkspaceId, placement.WindowId, placement.SpaceId, placement.Selection,
            Section, FolderId, beforeTab, row.Kind.OpensList ? row.Id : null);
    }

    #endregion
}

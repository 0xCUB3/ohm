using OhmKernel.Application;

namespace OhmKernel.Contracts;

#region Types

/// The picks a sidebar lift carries after any pins released from a mixed
/// selection are taken out, the released pin ids in sidebar order, and the
/// targets the surviving selection can reach.
public sealed record PreparedSidebarLift(SelectedTabs Picks, IReadOnlyList<Guid> ReleasedPinIds,
    DropTargetList Targets);

#endregion

/// Prepares one sidebar lift on a single captured session basis: previews the
/// picks, releases pinned tabs mixed with other tabs or folders, refuses a
/// pressed released pin with `PinnedTabsDragAlone`, and discovers the targets
/// the surviving lift can reach. Refresh after outline, tab, folder, Space
/// order, Space deletion, Space access or window changes.
[RefreshedBy(
    typeof(SidebarChanged),
    typeof(TabsChanged),
    typeof(FoldersChanged),
    typeof(SpacesChanged),
    typeof(WorkspaceChanged),
    typeof(SpaceSettingsChanged),
    typeof(SpaceLockChanged),
    typeof(WindowChanged),
    typeof(WindowClosed),
    typeof(WorkspaceClosed))]
public sealed record PrepareSidebarLift(Guid WorkspaceId, Guid WindowId, Guid SpaceId, Guid PressedRowId,
    IReadOnlyList<Guid> TabIds, IReadOnlyList<Guid> FolderIds) : Query<PreparedSidebarLift> {
    #region Actions - Answering

    internal override PreparedSidebarLift Answer(OhmApp app) => app.Device.PrepareLift(this, app.Pages);

    #endregion
}

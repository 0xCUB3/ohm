using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The menu of a split's header in the window `WindowId`, as the Mac's
/// `BrowserSidebarSplitGroupContextMenu` lays it out. A locked Space, or a
/// split the sidebar no longer draws, answers no rows. A platform whose
/// sidebar has a selection engaged asks `SelectionContextMenu` instead.
public sealed record SplitGroupContextMenu(Guid WorkspaceId, Guid WindowId, Guid SpaceId, Guid GroupId) : Query<MenuAnswer> {
    #region Actions - Answering

    internal override MenuAnswer Answer(OhmApp app) {
        if (SplitGroupMenuSubject.Of(app, WorkspaceId, WindowId, SpaceId, GroupId) is not { } subject) return new([]);
        return new MenuBuilder()
            .Add(SplitGroupMenuAction.Rename.Row(subject))
            .Add(SplitGroupMenuAction.ChangeIcon.Row(subject))
            .Add(SplitGroupMenuAction.ChangeColor.Row(subject))
            .Separator()
            .Add(SplitGroupMenuAction.SeparateAllTabs.Row(subject))
            .Separator()
            .Add(SplitGroupMenuAction.CloseSplit.Row(subject))
            .Build();
    }

    #endregion
}

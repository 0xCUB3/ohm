using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The dismissal action the sidebar offered for one tab, chosen by its
/// trailing button or a middle click.
public sealed record SidebarTabActionChoice(Guid WorkspaceId, Guid SpaceId, Guid TabId, SidebarTabAction Action,
    bool MiddleClick, bool IsNativeResident) : MenuChoice {
    #region Actions - Choosing

    internal override void Perform(MenuTurn turn) {
        if (turn.WindowId is not { } windowId
            || SidebarTabControls.ShownSpace(turn.App, WorkspaceId, windowId, SpaceId) is not { } space
            || space.Space.Tabs.FirstOrDefault(tab => tab.Id == TabId) is not { } tab) return;
        var loaded = turn.App.Pages.LoadedTabs(WorkspaceId, windowId).Contains(TabId)
            || SidebarTabControls.IsNativeResident(tab, IsNativeResident);
        Action.Run(turn, space, windowId, tab, loaded, MiddleClick);
    }

    #endregion
}

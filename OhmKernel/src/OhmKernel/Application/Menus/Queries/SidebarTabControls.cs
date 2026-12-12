using OhmKernel.Application;

namespace OhmKernel.Contracts;

#region Types

/// A tab's trailing button and its middle-click action, when offered.
public sealed record SidebarTabControl(Guid TabId, SidebarTabAction? Button, SidebarTabAction? MiddleClick);

#endregion

/// The dismissal controls for the tabs shown in one sidebar. The shell
/// reports residency only for native views, which have no core engine page.
public sealed record SidebarTabControls(Guid WorkspaceId, Guid WindowId, Guid SpaceId, IReadOnlyList<Guid> ResidentNativeTabIds)
    : Query<IReadOnlyList<SidebarTabControl>> {
    #region Actions - Answering

    internal override IReadOnlyList<SidebarTabControl> Answer(OhmApp app) {
        if (ShownSpace(app, WorkspaceId, WindowId, SpaceId) is not { } space) return [];
        var loaded = app.Pages.LoadedTabs(WorkspaceId, WindowId);
        var native = ResidentNativeTabIds.ToHashSet();
        var preferences = space.Workspace.Preferences(space.Session);
        List<SidebarTabControl> controls = [];
        foreach (var tab in space.Space.Tabs) {
            var action = SidebarTabAction.Offered(tab, loaded.Contains(tab.Id) || IsNativeResident(tab, native.Contains(tab.Id)),
                preferences);
            if (action is not null) controls.Add(new(tab.Id, action.Button(tab), action.MiddleClick()));
        }
        return controls;
    }

    internal static MenuSpace? ShownSpace(OhmApp app, Guid workspaceId, Guid windowId, Guid spaceId) {
        if (app.Device.OpenWindow(windowId) is not { } window) return null;
        lock (app.Device.Gate)
            if (window.WorkspaceId != workspaceId || window.ShownSpaceId != spaceId) return null;
        return MenuSpace.Unlocked(app, workspaceId, windowId, spaceId);
    }

    internal static bool IsNativeResident(TabState tab, bool resident) => resident && tab.NativeContent is not null;

    #endregion
}

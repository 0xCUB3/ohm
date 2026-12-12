using OhmKernel.Contracts;
using OhmKernel.Domain;

namespace OhmKernel.Application;

/// What a tab's menu acts on: one tab of an unlocked Space, as the window
/// that asked shows it, read in the window's reading direction.
internal sealed class TabMenuSubject {
    #region Variables

    /// The Space that holds the tab.
    internal MenuSpace Scope { get; }

    /// The tab.
    internal TabState Tab { get; }

    /// The window that asked.
    internal Guid WindowId { get; }

    /// The window's reading direction, which says which way a split card
    /// moves left or right.
    internal InterfaceLayoutDirection LayoutDirection { get; }

    internal Guid WorkspaceId => Scope.WorkspaceId;

    internal Guid SpaceId => Scope.Space.Id;

    /// The page that shows the tab, in the window that asked or another one,
    /// or null while the tab's page is not loaded.
    internal Page? Page => Scope.App.Pages.PageShowing(WorkspaceId, WindowId, Tab.Id);

    internal bool IsNativeResident { get; }

    internal bool IsLoaded => Page is not null || SidebarTabControls.IsNativeResident(Tab, IsNativeResident);

    /// The folder or group that holds the tab, or null at the top level.
    internal FolderState? Folder =>
        Tab.FolderId is { } folderId ? Scope.Space.Folders.FirstOrDefault(folder => folder.Id == folderId) : null;

    /// The members of the split the sidebar draws the tab in, in order, or
    /// none when it draws the tab on its own.
    internal IReadOnlyList<Guid> SplitMembers => Scope.Space.SplitRowContaining(Tab.Id)?.Members ?? [];

    /// The tab as a selection of itself, as the intents that act on picks
    /// take it.
    internal TabSelection Selection => new([Tab.Id], [], [Tab.Id]);

    #endregion

    #region Constructors

    private TabMenuSubject(MenuSpace scope, TabState tab, Guid windowId, InterfaceLayoutDirection layoutDirection,
        bool isNativeResident) {
        Scope = scope;
        Tab = tab;
        WindowId = windowId;
        LayoutDirection = layoutDirection;
        IsNativeResident = isNativeResident;
    }

    #endregion

    #region Actions - Reading

    /// The tab `tabId` of the unlocked Space `spaceId`, as the window
    /// `windowId` shows it, or null when the window, Space or tab is gone or
    /// the Space is locked.
    internal static TabMenuSubject? Of(OhmApp app, Guid workspaceId, Guid? windowId, Guid spaceId, Guid tabId,
        InterfaceLayoutDirection layoutDirection, bool isNativeResident = false) {
        if (windowId is not { } window || MenuSpace.Unlocked(app, workspaceId, window, spaceId) is not { } scope) return null;
        return scope.Space.Tabs.FirstOrDefault(tab => tab.Id == tabId) is { } found
            ? new(scope, found, window, layoutDirection, isNativeResident)
            : null;
    }

    #endregion
}

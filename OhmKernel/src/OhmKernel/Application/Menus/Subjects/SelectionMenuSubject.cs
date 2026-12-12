using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// What a selection's menu acts on: the tabs and folders a window's sidebar
/// picked in an unlocked Space, as `SelectionPreview` reads them, which the
/// window keeps itself.
internal sealed class SelectionMenuSubject {
    #region Variables

    /// The Space that holds the picks.
    internal MenuSpace Scope { get; }

    /// The window whose sidebar picked them.
    internal Guid WindowId { get; }

    /// What the picks hold.
    internal SelectedTabs Selected { get; }

    internal Guid WorkspaceId => Scope.WorkspaceId;

    internal Guid SpaceId => Scope.Space.Id;

    /// The picks as the intents that act on them take them.
    internal TabSelection Selection => Selected.Selection;

    /// How many tabs the picks hold.
    internal int Count => Selected.Members.Count;

    /// Whether the picks hold a folder, whose menu then moves them whole.
    internal bool HoldsFolders => Selection.FolderIds.Count > 0;

    #endregion

    #region Constructors

    private SelectionMenuSubject(MenuSpace scope, Guid windowId, SelectedTabs selected) {
        Scope = scope;
        WindowId = windowId;
        Selected = selected;
    }

    #endregion

    #region Actions - Reading

    /// The picks `tabIds` and `folderIds` of the unlocked Space `spaceId`, as
    /// the window `windowId` picked them, or null when the window or Space is
    /// gone, the Space is locked, or nothing picked is there any more.
    internal static SelectionMenuSubject? Of(OhmApp app, Guid workspaceId, Guid? windowId, Guid spaceId,
        IReadOnlyList<Guid> tabIds, IReadOnlyList<Guid> folderIds) {
        if (windowId is not { } window || MenuSpace.Unlocked(app, workspaceId, window, spaceId) is not { } scope) return null;
        var selected = new SelectionPreview(workspaceId, spaceId, tabIds, folderIds).Answer(app);
        return selected.Roots.Count > 0 ? new(scope, window, selected) : null;
    }

    /// Whether every picked tab is in `placement`'s section.
    internal bool AllIn(TabPlacement placement) => Selected.Members.All(member => member.Placement == placement);

    #endregion
}

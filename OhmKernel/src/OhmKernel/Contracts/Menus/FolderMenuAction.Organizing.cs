using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The rows that nest, rename, recolor, convert, move, archive and delete a
/// folder or group, and add it to the sidebar's selection, as
/// `BrowserFolderOrganizationMenuContent` and `BrowserSidebarSelectionMenu`
/// offer them.
public sealed partial class FolderMenuAction {
    #region Static Variables

    /// Makes a folder inside this one, opens this one so it shows, and starts
    /// renaming the new folder.
    public static readonly FolderMenuAction NewNestedFolder = new(name: "newNestedFolder", MenuLabel.NewNestedFolder,
        symbol: "folder.badge.plus", offers: subject => subject.Kind.HoldsFolders,
        allows: subject => subject.Scope.Allows(Nesting(subject, MenuSpace.CheckIds.Next())),
        perform: (subject, turn) => {
            var folderId = turn.App.Ids.Next();
            if (!turn.TryCommit(Nesting(subject, folderId), announces: false)) return;
            if (subject.Folder.IsCollapsed)
                turn.TryCommit(new CollapseFolder(subject.WorkspaceId, subject.SpaceId, subject.Folder.Id, Collapsed: false),
                    announces: false);
            turn.Request(new BeginFolderRename(subject.SpaceId, folderId));
        });

    public static readonly FolderMenuAction RenameFolder = Requesting(name: "renameFolder", MenuLabel.RenameFolder,
        symbol: "pencil", subject => new BeginFolderRename(subject.SpaceId, subject.Folder.Id), Of(FolderKind.Folder));

    public static readonly FolderMenuAction RenameGroup = Requesting(name: "renameGroup", MenuLabel.RenameGroup,
        symbol: "pencil", subject => new BeginFolderRename(subject.SpaceId, subject.Folder.Id), Of(FolderKind.Group));

    /// Opens the picker of a folder's artwork; a group wears none.
    public static readonly FolderMenuAction FolderIcon = Requesting(name: "folderIcon", MenuLabel.FolderIcon,
        symbol: "face.smiling", subject => new PickFolderIcon(subject.SpaceId, subject.Folder.Id),
        offers: subject => subject.Kind.ShowsArtwork);

    public static readonly FolderMenuAction FolderColor = Requesting(name: "folderColor", MenuLabel.FolderColor,
        symbol: "paintpalette", subject => new PickFolderColor(subject.SpaceId, subject.Folder.Id), Of(FolderKind.Folder));

    public static readonly FolderMenuAction GroupColor = Requesting(name: "groupColor", MenuLabel.GroupColor,
        symbol: "paintpalette", subject => new PickFolderColor(subject.SpaceId, subject.Folder.Id), Of(FolderKind.Group));

    /// Turns a folder of the open tabs into a group.
    public static readonly FolderMenuAction ConvertToGroup = Converting(name: "convertToGroup", MenuLabel.ConvertToGroup,
        symbol: "rectangle.stack", FolderKind.Folder, FolderKind.Group);

    public static readonly FolderMenuAction ConvertToFolder = Converting(name: "convertToFolder", MenuLabel.ConvertToFolder,
        symbol: "folder", FolderKind.Group, FolderKind.Folder);

    public static readonly FolderMenuAction MoveToSavedTabs = Moving(name: "moveToSavedTabs", MenuLabel.MoveToSavedTabs,
        symbol: "bookmark", TabPlacement.Saved, offers: subject => subject.IsOpen && subject.Kind == FolderKind.Folder);

    /// Moves a group to the saved tabs, which makes it a folder there.
    public static readonly FolderMenuAction MoveGroupToSavedTabs = Moving(name: "moveGroupToSavedTabs",
        MenuLabel.MoveToSavedTabsAsFolder, symbol: "bookmark", TabPlacement.Saved,
        offers: subject => subject.IsOpen && subject.Kind == FolderKind.Group);

    public static readonly FolderMenuAction MoveToCurrentTabs = Moving(name: "moveToCurrentTabs", MenuLabel.MoveToCurrentTabs,
        symbol: "rectangle.stack", TabPlacement.Current, offers: subject => !subject.IsOpen);

    /// Takes the folder out of the folder that holds it, from Move to Folder.
    public static readonly FolderMenuAction MoveToTopLevel = Committing(name: "moveToTopLevel", MenuLabel.TopLevel,
        symbol: "rectangle.topthird.inset.filled",
        (subject, _) => new MoveFolder(subject.WorkspaceId, subject.SpaceId, subject.Folder.Id, Placement: null, ParentId: null,
            BeforeFolderId: null, BeforeTabId: null),
        offers: subject => subject.Kind.HoldsFolders, enables: subject => subject.Folder.ParentId is not null);

    /// Archives every tab a folder of the open tabs holds, as a selection of
    /// those tabs, announcing a refusal as the Mac's batch actions do. The
    /// Mac first asks each page whether it may close (`performPageDismissal`
    /// in `BrowserTabBatchActions.perform`,
    /// `OhmShared/Features/Sidebar/Services/BrowserTabBatchActions.swift`);
    /// that gating is added when the Mac adopts this row. Until then it
    /// commits at once, as the desktop interface does today.
    public static readonly FolderMenuAction ArchiveTabs = new(name: "archiveTabs", MenuLabel.ArchiveTabs, symbol: "archivebox",
        offers: subject => subject.IsOpen,
        allows: subject => subject.Tabs is { } tabs && subject.Scope.Allows(Archiving(subject, tabs)),
        perform: (subject, turn) => {
            if (subject.Tabs is { } tabs) turn.TryCommit(Archiving(subject, tabs), announces: true);
        },
        announces: true);

    /// Puts away every loaded page a saved folder holds, keeping its tabs
    /// saved, as the Mac's `BrowserFolderGroup.closeAllTabs` unloads them from
    /// the folder's header. Only the header's button chooses it; the folder's
    /// menu doesn't list it, as on the Mac.
    public static readonly FolderMenuAction UnloadAllTabs = new(name: "unloadAllTabs", MenuLabel.UnloadAllTabs, symbol: "minus",
        offers: subject => !subject.IsOpen,
        allows: subject => subject.TabsToPutAway is { Count: > 0 } loaded && subject.Scope.Allows(Unloading(subject, loaded)),
        perform: (subject, turn) => {
            if (subject.TabsToPutAway is { Count: > 0 } loaded) turn.TryCommit(Unloading(subject, loaded), announces: false);
        });

    /// Asks the person to confirm deleting a folder with what it holds.
    public static readonly FolderMenuAction DeleteFolder = Requesting(name: "deleteFolder", MenuLabel.DeleteFolder,
        symbol: "trash", subject => new ConfirmDeleteFolder(subject.SpaceId, subject.Folder.Id), Of(FolderKind.Folder),
        enables: subject => subject.Scope.Allows(new DeleteFolderAndContents(subject.WorkspaceId, subject.WindowId,
            subject.SpaceId, subject.Folder.Id)),
        isDestructive: true);

    /// Ungroups a group at once; its tabs stay where they are.
    public static readonly FolderMenuAction Ungroup = Committing(name: "ungroup", MenuLabel.Ungroup,
        symbol: "rectangle.stack.badge.minus",
        (subject, _) => new DeleteFolder(subject.WorkspaceId, subject.SpaceId, subject.Folder.Id), Of(FolderKind.Group));

    /// Adds the folder to the sidebar's selection, where the platform's menus
    /// select.
    public static readonly FolderMenuAction AddToSelection = Requesting(name: "addToSelection", MenuLabel.AddToSelection,
        symbol: "plus.circle", subject => new AddFolderToSidebarSelection(subject.SpaceId, subject.Folder.Id),
        offers: subject => subject.Scope.Platform.SupportsMenuSelectionActions);

    public static readonly FolderMenuAction SelectAllItems = Requesting(name: "selectAllItems", MenuLabel.SelectAllItems,
        symbol: "checkmark.circle", subject => new SelectAllSidebarItems(subject.SpaceId),
        offers: subject => subject.Scope.Platform.SupportsMenuSelectionActions);

    #endregion

    #region Actions - Organizing

    /// Archives `tabs`, the subject's tabs as picks.
    private static CloseTabs Archiving(FolderMenuSubject subject, TabSelection tabs) =>
        new(subject.WorkspaceId, subject.WindowId, subject.SpaceId, tabs);

    /// Puts away `tabIds`, the saved folder's loaded tabs.
    private static PutAwayTabs Unloading(FolderMenuSubject subject, IReadOnlyList<Guid> tabIds) =>
        new(subject.WorkspaceId, subject.WindowId, subject.SpaceId, tabIds);

    /// A new folder inside the subject's, in its section, with the core's
    /// first name and look.
    private static CreateFolder Nesting(FolderMenuSubject subject, Guid folderId) => new(subject.WorkspaceId, subject.SpaceId,
        folderId, subject.Folder.Location, subject.Folder.Id, FolderKind.Folder.NewTitle, FolderState.DefaultColor,
        FolderState.DefaultSymbol, [], LeavesSplits: false);

    /// A row that turns a folder of the open tabs of kind `from` into one of
    /// kind `to`.
    private static FolderMenuAction Converting(string name, MenuLabel label, string symbol, FolderKind from, FolderKind to) =>
        Committing(name, label, symbol,
            (subject, _) => new SetFolderGroup(subject.WorkspaceId, subject.SpaceId, subject.Folder.Id, to.IsGroup),
            offers: subject => subject.IsOpen && subject.Kind == from);

    #endregion
}

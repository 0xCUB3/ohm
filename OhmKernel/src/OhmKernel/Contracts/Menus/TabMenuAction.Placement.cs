using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The rows that move a tab between the pinned, open and saved tabs and into
/// or out of a folder or group, as `BrowserTabOrganizationMenuContent` offers
/// them. Unpin takes Pin's place and Unsave Save's, so each pair reads as one.
public sealed partial class TabMenuAction {
    #region Static Variables

    public static readonly TabMenuAction Pin = Moving(name: "pin", MenuLabel.PinTab, symbol: "pin", TabPlacement.Pinned,
        offers: subject => subject.Tab.Placement != TabPlacement.Pinned);

    /// Moves a pinned tab to the open tabs, as Pin or Unpin Tab does.
    public static readonly TabMenuAction Unpin = Moving(name: "unpin", MenuLabel.UnpinTab, symbol: "pin.slash",
        TabPlacement.Current, offers: subject => subject.Tab.Placement == TabPlacement.Pinned);

    /// Moves a saved tab back among the open tabs, as Save or Unsave Tab does.
    public static readonly TabMenuAction Unsave = Moving(name: "unsave", MenuLabel.UnsaveTab, symbol: "bookmark.slash",
        TabPlacement.Current, offers: subject => subject.Tab.Placement == TabPlacement.Saved);

    public static readonly TabMenuAction Save = Moving(name: "save", MenuLabel.SaveTab, symbol: "bookmark", TabPlacement.Saved,
        offers: subject => subject.Tab.Placement == TabPlacement.Current && !subject.Tab.IsStartPage);

    /// Files the tab into a new group, whose name then starts editing.
    public static readonly TabMenuAction NewGroup = MakingFolder(name: "newGroup", MenuLabel.NewGroup,
        symbol: "rectangle.stack.badge.plus", FolderKind.Group, TabPlacement.Current, Organizes);

    /// Files the tab into a new folder of the open tabs, whose name then
    /// starts editing.
    public static readonly TabMenuAction NewFolder = MakingFolder(name: "newFolder", MenuLabel.NewFolder,
        symbol: "folder.badge.plus", FolderKind.Folder, TabPlacement.Current, Organizes);

    /// Saves the tab into a new folder, opens Saved Tabs and starts renaming the folder.
    public static readonly TabMenuAction NewSavedFolder = MakingFolder(name: "newSavedFolder", MenuLabel.NewFolder,
        symbol: "folder.badge.plus", FolderKind.Folder, TabPlacement.Saved, offers: _ => true);

    public static readonly TabMenuAction RemoveFromFolder = RemovingFrom(name: "removeFromFolder", MenuLabel.RemoveFromFolder,
        FolderKind.Folder);

    public static readonly TabMenuAction RemoveFromGroup = RemovingFrom(name: "removeFromGroup", MenuLabel.RemoveFromGroup,
        FolderKind.Group);

    /// Saves the tab at the top level of the saved tabs, from Save in Folder.
    public static readonly TabMenuAction SaveToSavedTabs = Moving(name: "saveToSavedTabs", MenuLabel.SavedTabs,
        symbol: "bookmark", TabPlacement.Saved, offers: _ => true,
        enables: subject => !(subject.Tab.Placement == TabPlacement.Saved && subject.Tab.FolderId is null));

    /// Moves a saved tab among the open tabs. A pinned tab unpins instead.
    public static readonly TabMenuAction MoveToCurrentTabs = Moving(name: "moveToCurrentTabs", MenuLabel.MoveToCurrentTabs,
        symbol: "rectangle.stack", TabPlacement.Current,
        offers: subject => subject.Tab.Placement.IsDurable && subject.Tab.Placement != TabPlacement.Pinned);

    #endregion

    #region Actions - Folders

    /// Whether the tab may go into a folder or group of the open tabs: an
    /// open tab other than a Start Page.
    internal static bool Organizes(TabMenuSubject subject) => !subject.Tab.Placement.IsDurable && !subject.Tab.IsStartPage;

    /// A row that files a tab into a new folder or group, then starts renaming it.
    private static TabMenuAction MakingFolder(string name, MenuLabel label, string symbol, FolderKind kind,
        TabPlacement placement, Func<TabMenuSubject, bool> offers) {
        SessionIntent Making(TabMenuSubject subject, Guid folderId) => new CreateFolder(subject.WorkspaceId, subject.SpaceId,
            folderId, placement, ParentId: null, kind.NewTitle, FolderState.DefaultColor, FolderState.DefaultSymbol,
            [subject.Tab.Id], LeavesSplits: false, kind.IsGroup);
        return new(name, label, symbol, offers,
            subject => subject.Scope.Allows(Making(subject, MenuSpace.CheckIds.Next())),
            (subject, turn) => {
                var folderId = turn.App.Ids.Next();
                if (!turn.TryCommit(Making(subject, folderId), announces: false)) return;
                if (placement.IsDurable)
                    turn.TryCommit(new ExpandSavedTabs(subject.WorkspaceId, subject.SpaceId, IsExpanded: true), announces: false);
                turn.Request(new BeginFolderRename(subject.SpaceId, folderId));
            });
    }

    /// A row that takes an open tab out of the folder of `kind` that holds
    /// it, to sit just after the outermost folder around it at the top level
    /// of the open tabs. A row is asked whether it can run only once its menu
    /// holds it, so the tab is in a folder when the intent is made.
    private static TabMenuAction RemovingFrom(string name, MenuLabel label, FolderKind kind) => Committing(name, label,
        symbol: "folder.badge.minus",
        (subject, _) => {
            var (beforeTabId, beforeFolderId) = subject.Scope.Space.SlotAfterOutermostFolder(subject.Tab.FolderId!.Value);
            return new FileTabs(subject.WorkspaceId, subject.WindowId, subject.SpaceId, subject.Selection, TabPlacement.Current,
                FolderId: null, beforeTabId, beforeFolderId, LeavesSplits: false);
        },
        offers: subject => Organizes(subject) && subject.Folder is { } folder && FolderKind.Of(folder) == kind);

    #endregion
}

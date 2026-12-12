using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The rows a Space's header and the sidebar's empty area offer beside the
/// commands they show, as `BrowserSpaceHeaderActionsMenu` and
/// `BrowserSidebarBackgroundAction` offer them. A compact shell's header
/// carries its own window, password, private-tabs and settings entries,
/// which a desktop's shell offers elsewhere.
public sealed partial class SpaceMenuAction {
    #region Static Variables

    /// Makes a folder at the top of the saved tabs, opens the saved tabs so
    /// it shows, and starts renaming it.
    public static readonly SpaceMenuAction NewSavedFolder = Committing(name: "newSavedFolder", MenuLabel.NewFolder,
        symbol: "folder.badge.plus",
        (scope, ids) => new CreateFolder(scope.WorkspaceId, scope.Space.Id, ids.Next(), TabPlacement.Saved, ParentId: null,
            FolderKind.Folder.NewTitle, FolderState.DefaultColor, FolderState.DefaultSymbol, [], LeavesSplits: false),
        offers: Shows,
        then: (scope, turn, committed) => {
            turn.TryCommit(new ExpandSavedTabs(scope.WorkspaceId, scope.Space.Id, IsExpanded: true), announces: false);
            turn.Request(new BeginFolderRename(scope.Space.Id, committed.FolderId));
        });

    /// Sorts the Space's loose open tabs into groups by topic, where the
    /// platform tidies on the device. Whether Tidy is ready and has enough
    /// tabs to sort is the platform's to say, so the menu takes it from the
    /// question, and the platform's Tidy checks again when it runs.
    public static readonly SpaceMenuAction TidyOpenTabs = Requesting(name: "tidyOpenTabs", MenuLabel.TidyOpenTabs,
        symbol: "wand.and.sparkles", scope => new TidyOpenTabs(scope.Space.Id),
        offers: scope => Shows(scope) && scope.Platform.SupportsTabTidying && !scope.IsPrivate);

    public static readonly SpaceMenuAction ShowPasswords = Requesting(name: "showPasswords", MenuLabel.Passwords,
        symbol: "key.fill", scope => new ShowPasswords(scope.Space.Id),
        offers: scope => Shows(scope) && !scope.IsPrivate && (scope.Platform.SupportsCompactHeaderActions
            || (scope.App.HasNativeLoginTestSession && scope.Workspace.Kind.KeepsFile)));

    /// Closes every private tab, offered while private browsing is on.
    public static readonly SpaceMenuAction ClosePrivateTabs = Requesting(name: "closePrivateTabs", MenuLabel.ClosePrivateTabs,
        symbol: "xmark.square", scope => new ClosePrivateBrowsing(scope.WorkspaceId),
        offers: scope => Shows(scope) && scope.Platform.SupportsCompactHeaderActions && scope.IsPrivate, isDestructive: true);

    public static readonly SpaceMenuAction OpenSettings = Requesting(name: "openSettings", MenuLabel.Settings,
        symbol: "gearshape", _ => new OpenSettings(), offers: scope => Shows(scope) && scope.Platform.SupportsCompactHeaderActions);

    /// Opens the Space's settings on its appearance page.
    public static readonly SpaceMenuAction EditSpace = Requesting(name: "editSpace", MenuLabel.EditSpace, symbol: "pencil",
        scope => new OpenSpaceAppearance(scope.Space.Id), offers: Shows);

    /// Makes a Space at the end, which the window shows, and opens its
    /// settings with its name ready to type.
    public static readonly SpaceMenuAction NewSpace = Committing(name: "newSpace", MenuLabel.NewSpace, symbol: "plus",
        (scope, ids) => new CreateSpace(scope.WorkspaceId, scope.WindowId ?? Guid.Empty, ids.Next()),
        offers: scope => Shows(scope) && scope.WindowId is not null,
        then: (_, turn, committed) => Opening(turn, committed.SpaceId), announces: true);

    /// Makes a Sub-Space after this Space, sharing its sign-ins, which the
    /// window shows.
    public static readonly SpaceMenuAction NewSubSpaceHere = Committing(name: "newSubSpaceHere", MenuLabel.NewSubSpace,
        symbol: "plus.square.on.square",
        (scope, ids) => new AddSubSpace(scope.WorkspaceId, scope.WindowId ?? Guid.Empty, ids.Next(), scope.Space.Id),
        offers: scope => Shows(scope) && !scope.IsPrivate && scope.WindowId is not null, announces: true);

    #endregion

    #region Actions - Spaces

    /// Opens the settings of the Space `spaceId` a row just made, on its
    /// appearance page with its name ready to type.
    private static void Opening(MenuTurn turn, Guid spaceId) {
        turn.Request(new OpenSpaceAppearance(spaceId));
        turn.Request(new BeginSpaceRename(spaceId));
    }

    #endregion
}

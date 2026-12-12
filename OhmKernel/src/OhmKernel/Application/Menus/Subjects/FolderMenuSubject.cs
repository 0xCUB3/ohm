using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// What a folder's or group's menu acts on: one folder of an unlocked Space,
/// as the window that asked shows it.
internal sealed class FolderMenuSubject {
    #region Variables

    /// The Space that holds the folder.
    internal MenuSpace Scope { get; }

    /// The folder or group.
    internal FolderState Folder { get; }

    /// The window that asked.
    internal Guid WindowId { get; }

    internal Guid WorkspaceId => Scope.WorkspaceId;

    internal Guid SpaceId => Scope.Space.Id;

    /// Whether the folder is a folder or a group.
    internal FolderKind Kind => FolderKind.Of(Folder);

    /// Whether the folder sits among the open tabs.
    internal bool IsOpen => !Folder.Location.IsDurable;

    /// Every tab the folder holds, however deep, as picks the intents that
    /// act on picks take, or null when it holds none.
    internal TabSelection? Tabs => Scope.Space.TabIdsInFolder(Folder.Id) is { Count: > 0 } tabIds
        ? new SelectionPreview(WorkspaceId, SpaceId, tabIds, []).Answer(Scope.App).Selection
        : null;

    /// The tabs whose pages the folder header may put away. The header checks
    /// residency of native views, which the core does not host.
    internal IReadOnlyList<Guid> TabsToPutAway {
        get {
            var loaded = Scope.App.Pages.LoadedTabs(WorkspaceId, WindowId);
            var contained = Scope.Space.TabIdsInFolder(Folder.Id).ToHashSet();
            return [.. Scope.Space.Tabs.Where(tab => contained.Contains(tab.Id)
                && (loaded.Contains(tab.Id) || tab.NativeContent is not null)).Select(tab => tab.Id)];
        }
    }

    #endregion

    #region Constructors

    private FolderMenuSubject(MenuSpace scope, FolderState folder, Guid windowId) {
        Scope = scope;
        Folder = folder;
        WindowId = windowId;
    }

    #endregion

    #region Actions - Reading

    /// The folder `folderId` of the unlocked Space `spaceId`, as the window
    /// `windowId` shows it, or null when the window, Space or folder is gone
    /// or the Space is locked.
    internal static FolderMenuSubject? Of(OhmApp app, Guid workspaceId, Guid? windowId, Guid spaceId, Guid folderId) {
        if (windowId is not { } window || MenuSpace.Unlocked(app, workspaceId, window, spaceId) is not { } scope) return null;
        return scope.Space.Folders.FirstOrDefault(folder => folder.Id == folderId) is { } found ? new(scope, found, window) : null;
    }

    #endregion
}

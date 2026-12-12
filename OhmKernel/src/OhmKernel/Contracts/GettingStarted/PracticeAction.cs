using OhmKernel.Application;
using OhmKernel.Domain;

namespace OhmKernel.Contracts;

/// An action button offered by a Getting Started lesson or Split View practice
/// card: its pointer and touch labels, symbols, button emphasis and the core
/// edit it performs on the practice workspace, matching
/// `BrowserGettingStartedLessonActions.swift` and `BrowserGettingStartedPractice.swift`.
/// An action travels as its index in `All`, so `All` is append-only.
public sealed class PracticeAction {
    #region Static Variables

    private const string WeekendsFolderTitle = "Weekends";
    private const string IdeasFolderTitle = "Ideas";

    /// Pins the practice Gmail tab, matching `BrowserGettingStartedPinAction`
    /// and `BrowserStore.pinTab(_:)`. Refused with `UnknownTab` when Gmail is gone.
    public static readonly PracticeAction PinMail = new(
        name: "pinMail",
        title: "Pin Gmail",
        touchTitle: "Pin Gmail",
        symbol: "pin.fill",
        touchSymbol: "pin.fill",
        isPrimary: true,
        perform: PerformPinMail);

    /// Saves the practice trail tab into the first saved folder or the top level
    /// of Saved, matching `BrowserGettingStartedSaveAction` and
    /// `BrowserStore.saveTab(_:)`. Refused with `UnknownTab` when the trail tab is gone.
    public static readonly PracticeAction SaveTrail = new(
        name: "saveTrail",
        title: "Save this tab",
        touchTitle: "Save A weekend away",
        symbol: "bookmark.fill",
        touchSymbol: "bookmark",
        isPrimary: true,
        perform: PerformSaveTrail);

    /// Creates the top-level saved folder "Weekends" once, matching
    /// `BrowserGettingStartedPractice.addFolder(nested: false)`.
    public static readonly PracticeAction AddFolder = new(
        name: "addFolder",
        title: "Add folder",
        touchTitle: "Add folder",
        symbol: "folder.badge.plus",
        touchSymbol: "folder.badge.plus",
        isPrimary: false,
        perform: PerformAddFolder);

    /// Creates "Weekends" if missing and nests "Ideas" inside it once, matching
    /// `BrowserGettingStartedPractice.addFolder(nested: true)`.
    public static readonly PracticeAction NestFolder = new(
        name: "nestFolder",
        title: "Nest a folder",
        touchTitle: "Nest a folder",
        symbol: "folder",
        touchSymbol: "folder",
        isPrimary: false,
        perform: PerformNestFolder);

    /// Archives the practice Space's open tabs except the shown one, matching
    /// `BrowserGettingStartedCleanUpAction`. Refused with `NoCurrentTabs` when none can clear.
    public static readonly PracticeAction ClearOtherTabs = new(
        name: "clearOtherTabs",
        title: "Clear Other Tabs",
        touchTitle: "Clear Other Tabs",
        symbol: "archivebox",
        touchSymbol: "archivebox",
        isPrimary: true,
        perform: PerformClearOtherTabs);

    /// Joins Packing list to A weekend away in a Split View, matching
    /// `BrowserGettingStartedPractice.makeSplit()`. Refused with `UnknownTab`
    /// when either tab is missing or `AlreadyInSplit` when already split.
    public static readonly PracticeAction SplitExampleTabs = new(
        name: "splitExampleTabs",
        title: "Add Packing list",
        touchTitle: "Add Packing list",
        symbol: "plus.rectangle.on.rectangle",
        touchSymbol: "plus.rectangle.on.rectangle",
        isPrimary: true,
        perform: PerformSplitExampleTabs);

    /// Every practice action, in append-only order.
    public static IReadOnlyList<PracticeAction> All { get; } = [
        PinMail, SaveTrail, AddFolder, NestFolder, ClearOtherTabs, SplitExampleTabs
    ];

    #endregion

    #region Variables

    /// The action's stable spelling, used for lookup.
    public string Name { get; }

    /// The button title in the pointer guide.
    [Localized]
    public string Title { get; }

    /// The button title in the touch guide.
    [Localized]
    public string TouchTitle { get; }

    /// The SF Symbol drawn on the button in the pointer guide.
    public string Symbol { get; }

    /// The SF Symbol drawn on the button in the touch guide.
    public string TouchSymbol { get; }

    /// Whether the button takes primary emphasis rather than secondary emphasis.
    public bool IsPrimary { get; }

    /// Runs this action against the practice Space and returns the resulting session edit.
    private readonly Func<NativeSessionAuthority, SessionTurn, Guid, Guid, SpaceState, SessionEdit?> perform;

    #endregion

    #region Constructors

    private PracticeAction(string name, string title, string touchTitle, string symbol, string touchSymbol,
        bool isPrimary, Func<NativeSessionAuthority, SessionTurn, Guid, Guid, SpaceState, SessionEdit?> perform) {
        Name = name;
        Title = title;
        TouchTitle = touchTitle;
        Symbol = symbol;
        TouchSymbol = touchSymbol;
        IsPrimary = isPrimary;
        this.perform = perform;
    }

    #endregion

    #region Actions - Lookup

    /// The action with spelling `name`, or null when none matches.
    public static PracticeAction? Named(string? name) => All.FirstOrDefault(action => action.Name == name);

    /// The title this action shows on `platform`.
    public string TitleFor(DevicePlatform platform) {
        ArgumentNullException.ThrowIfNull(platform);
        return platform.UsesTouchGuide ? TouchTitle : Title;
    }

    /// The SF Symbol this action shows on `platform`.
    public string SymbolFor(DevicePlatform platform) {
        ArgumentNullException.ThrowIfNull(platform);
        return platform.UsesTouchGuide ? TouchSymbol : Symbol;
    }

    #endregion

    #region Actions - Practice

    /// Applies this action to `space` inside the practice workspace `workspaceId`.
    internal SessionEdit? Perform(NativeSessionAuthority workspace, SessionTurn turn, Guid workspaceId, Guid windowId,
        SpaceState space) => perform(workspace, turn, workspaceId, windowId, space);

    private static SessionEdit? PerformPinMail(NativeSessionAuthority workspace, SessionTurn turn, Guid workspaceId,
        Guid windowId, SpaceState space) {
        var mail = PracticeTabIn(space, PracticeTab.Mail);
        if (mail.Placement == TabPlacement.Pinned) return null;
        return new TogglePin(workspaceId, space.Id, mail.Id).Edit(workspace, turn);
    }

    private static SessionEdit? PerformSaveTrail(NativeSessionAuthority workspace, SessionTurn turn, Guid workspaceId,
        Guid windowId, SpaceState space) {
        var trail = PracticeTabIn(space, PracticeTab.Trail);
        var folderId = space.Folders.FirstOrDefault(folder => folder.Location == TabPlacement.Saved)?.Id;
        if (trail.Placement == TabPlacement.Saved && trail.FolderId == folderId) return null;
        return new MoveTab(workspaceId, space.Id, trail.Id, TabPlacement.Saved, folderId, BeforeTabId: null,
            LeavesSplit: false).Edit(workspace, turn);
    }

    private static SessionEdit? PerformAddFolder(NativeSessionAuthority workspace, SessionTurn turn, Guid workspaceId,
        Guid windowId, SpaceState space) {
        if (space.Folders.Any(folder => folder.Title == WeekendsFolderTitle && folder.ParentId is null)) return null;
        return new CreateFolder(workspaceId, space.Id, turn.Ids.Next(), TabPlacement.Saved, ParentId: null,
            WeekendsFolderTitle, FolderState.DefaultColor, FolderState.DefaultSymbol, [], LeavesSplits: false,
            IsGroup: false).Edit(workspace, turn);
    }

    private static SessionEdit? PerformNestFolder(NativeSessionAuthority workspace, SessionTurn turn, Guid workspaceId,
        Guid windowId, SpaceState space) {
        var existingParent = space.Folders.FirstOrDefault(folder =>
            folder.Title == WeekendsFolderTitle && folder.ParentId is null);
        if (existingParent is not null && space.Folders.Any(folder => folder.ParentId == existingParent.Id)) return null;
        return workspace.Organizing(turn.Basis, space.Id, SyncStaging.Creation, edited => {
            Guid parentId;
            if (existingParent is null) {
                parentId = turn.Ids.Next();
                edited.AddFolder(parentId, WeekendsFolderTitle, TabPlacement.Saved, null, false);
                edited.SetFolderColor(parentId, FolderState.DefaultColor);
                edited.SetFolderSymbol(parentId, FolderState.DefaultSymbol);
            } else {
                parentId = existingParent.Id;
            }
            Guid childId = turn.Ids.Next();
            edited.AddFolder(childId, IdeasFolderTitle, TabPlacement.Saved, parentId, false);
            edited.SetFolderColor(childId, FolderState.DefaultColor);
            edited.SetFolderSymbol(childId, FolderState.DefaultSymbol);
        });
    }

    private static SessionEdit? PerformClearOtherTabs(NativeSessionAuthority workspace, SessionTurn turn,
        Guid workspaceId, Guid windowId, SpaceState space) =>
        new ClearCurrentTabs(workspaceId, windowId, space.Id, turn.Ids.Next(), KeepsShownTab: true).Edit(workspace, turn);

    private static SessionEdit? PerformSplitExampleTabs(NativeSessionAuthority workspace, SessionTurn turn,
        Guid workspaceId, Guid windowId, SpaceState space) {
        var packing = PracticeTabIn(space, PracticeTab.Packing);
        var trail = PracticeTabIn(space, PracticeTab.Trail);
        return workspace.Joining(turn.Basis, space, BrowserTabCollection.Restore(space), windowId, packing.Id,
            trail.Id, index: null, turn.Pages, turn.Now, turn.Ids);
    }

    private static TabState PracticeTabIn(SpaceState space, PracticeTab target) =>
        space.Tabs.FirstOrDefault(tab => tab.Url == target.Url) ?? throw new Rejected(new UnknownTab(Guid.Empty));

    #endregion
}

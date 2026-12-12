using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The rows that split a tab, keep, unload, copy, close or delete it, and add
/// it to the sidebar's selection, as `BrowserTabOrganizationMenuContent` and
/// `BrowserSidebarSelectionMenu` offer them.
public sealed partial class TabMenuAction {
    #region Static Variables

    /// Splits the tab with the one the window shows.
    public static readonly TabMenuAction SplitWithCurrentTab = Committing(name: "splitWithCurrentTab",
        MenuLabel.SplitWithCurrentTab, symbol: "rectangle.split.2x1",
        (subject, _) => new JoinSplit(subject.WorkspaceId, subject.WindowId, subject.SpaceId, subject.Tab.Id,
            subject.Scope.ShownTabId ?? Guid.Empty, Index: null),
        offers: subject => subject.Scope.Platform.SupportsSplitView,
        enables: subject => subject.Scope.ShownTabId is { } shown && shown != subject.Tab.Id);

    /// Moves the card one place to the person's left. The row stays while the
    /// card reaches the end, dimmed, so the menu does not jump as it moves.
    public static readonly TabMenuAction MoveLeft = MovingInSplit(name: "moveLeft", MenuLabel.MoveLeft, symbol: "arrow.left",
        direction => direction.LeftOffset);

    public static readonly TabMenuAction MoveRight = MovingInSplit(name: "moveRight", MenuLabel.MoveRight,
        symbol: "arrow.right", direction => direction.RightOffset);

    /// Takes the tab out of the split the sidebar draws it in.
    public static readonly TabMenuAction RemoveFromSplit = Committing(name: "removeFromSplit", MenuLabel.RemoveFromSplit,
        symbol: "rectangle.badge.minus", (subject, _) => new LeaveSplit(subject.WorkspaceId, subject.SpaceId, subject.Tab.Id),
        offers: IsSplit);

    public static readonly TabMenuAction KeepLoaded = Committing(name: "keepLoaded", MenuLabel.KeepLoaded, symbol: "lock",
        (subject, _) => new KeepPageLoaded(subject.WorkspaceId, subject.SpaceId, subject.Tab.Id, Keeps: true),
        offers: subject => subject.Tab.NativeContent is null && !subject.Tab.KeepsPageLoaded);

    public static readonly TabMenuAction StopKeepingLoaded = Committing(name: "stopKeepingLoaded", MenuLabel.StopKeepingLoaded,
        symbol: "lock.open", (subject, _) => new KeepPageLoaded(subject.WorkspaceId, subject.SpaceId, subject.Tab.Id, Keeps: false),
        offers: subject => subject.Tab.NativeContent is null && subject.Tab.KeepsPageLoaded);

    /// Lets an open tab's loaded page go, keeping the tab.
    public static readonly TabMenuAction Unload = new(name: "unload", MenuLabel.UnloadTab, symbol: "minus",
        offers: subject => subject.Page is not null && !subject.Tab.Placement.IsDurable && subject.Tab.NativeContent is null,
        allows: _ => true, perform: (subject, turn) => turn.UnloadTabs(subject.Scope, [subject.Tab.Id]));

    /// Puts a pinned or saved tab's loaded page away, keeping the tab.
    public static readonly TabMenuAction PutPageAway = Committing(name: "putPageAway", MenuLabel.CloseTab, symbol: "xmark",
        (subject, _) => new PutAwayTabs(subject.WorkspaceId, subject.WindowId, subject.SpaceId, [subject.Tab.Id]),
        offers: subject => subject.IsLoaded && subject.Tab.Placement.IsDurable);

    public static readonly TabMenuAction Duplicate = Committing(name: "duplicate", MenuLabel.DuplicateTab,
        symbol: "plus.square.on.square",
        (subject, _) => new DuplicateTab(subject.WorkspaceId, subject.WindowId, subject.SpaceId, subject.Tab.Id, Placement: null,
            Shows: true));

    /// Archives an open tab.
    public static readonly TabMenuAction Close = Committing(name: "close", MenuLabel.CloseTab, symbol: "xmark",
        (subject, _) => new CloseTab(subject.WorkspaceId, subject.WindowId, subject.SpaceId, subject.Tab.Id),
        offers: subject => !subject.Tab.Placement.IsDurable, isDestructive: true);

    /// Deletes a pinned or saved tab.
    public static readonly TabMenuAction Delete = Committing(name: "delete", MenuLabel.DeleteTab, symbol: "trash",
        (subject, _) => new DeleteTab(subject.WorkspaceId, subject.WindowId, subject.SpaceId, subject.Tab.Id),
        offers: subject => subject.Tab.Placement.IsDurable, isDestructive: true);

    /// Adds the tab to the sidebar's selection, where the platform's menus
    /// select.
    public static readonly TabMenuAction AddToSelection = Requesting(name: "addToSelection", MenuLabel.AddToSelection,
        symbol: "plus.circle", subject => new AddTabToSidebarSelection(subject.SpaceId, subject.Tab.Id),
        offers: subject => subject.Scope.Platform.SupportsMenuSelectionActions);

    public static readonly TabMenuAction SelectAllTabs = Requesting(name: "selectAllTabs", MenuLabel.SelectAllTabs,
        symbol: "checkmark.circle", subject => new SelectAllSidebarItems(subject.SpaceId),
        offers: subject => subject.Scope.Platform.SupportsMenuSelectionActions);

    #endregion

    #region Actions - Splits

    /// Whether the sidebar draws the tab in a split of two cards or more.
    private static bool IsSplit(TabMenuSubject subject) => subject.SplitMembers.Count > 1;

    /// A row that moves the card one place along its split, by the offset
    /// `offset` gives in the window's reading direction, enabled while there
    /// is a card there.
    private static TabMenuAction MovingInSplit(string name, MenuLabel label, string symbol,
        Func<InterfaceLayoutDirection, int> offset) => Committing(name, label, symbol,
        (subject, _) => new StepSplitMember(subject.WorkspaceId, subject.SpaceId, subject.Tab.Id, offset(subject.LayoutDirection)),
        offers: IsSplit,
        enables: subject => InterfaceLayoutDirection.CanStep(IndexIn(subject.SplitMembers, subject.Tab.Id),
            subject.SplitMembers.Count, offset(subject.LayoutDirection)));

    private static int IndexIn(IReadOnlyList<Guid> members, Guid tabId) {
        for (int index = 0; index < members.Count; index++) {
            if (members[index] == tabId) return index;
        }
        return -1;
    }

    #endregion
}

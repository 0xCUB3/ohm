using OhmKernel.Application;

using static OhmKernel.Contracts.ShortcutModifiers;

namespace OhmKernel.Contracts;

public sealed partial class ShortcutCommand {
    #region Static Variables

    public static readonly ShortcutCommand ToggleSelectedTabPinned = new(Kinds.ToggleSelectedTabPinned,
        name: "toggleSelectedTabPinned", ShortcutSection.Tabs, title: "Pin or Unpin Current Tab", symbol: "pin",
        shortcuts: Everywhere(Character("d", Command)), searchTerms: "favorite bookmark pin unpin",
        menuTitle: "Pin or Unpin Tab", availableWhen: (facts, _) => facts.ShownTab is not null,
        whenPageUsesKeys: ShortcutPreference.UseBoth,
        perform: run => {
            if (run.ShownSpace is { } space && run.ShownTab is { } tab)
                run.TryCommit(new TogglePin(run.WorkspaceId, space.Id, tab.Id), announcesRejection: true);
        });

    public static readonly ShortcutCommand DuplicateTab = new(Kinds.DuplicateTab, name: "duplicateTab", ShortcutSection.Tabs,
        title: "Duplicate Tab", symbol: "plus.square.on.square",
        availableWhen: (facts, _) => facts.ShownTab is { IsStartPage: false },
        perform: run => {
            if (run.WindowId is { } windowId && run.ShownSpace is { } space && run.ShownTab is { IsStartPage: false } tab)
                run.TryCommit(new DuplicateTab(run.WorkspaceId, windowId, space.Id, tab.Id, Placement: null, Shows: true));
        });

    public static readonly ShortcutCommand ReopenClosedTab = new(Kinds.ReopenClosedTab, name: "reopenClosedTab",
        ShortcutSection.Tabs, title: "Reopen Last Closed Tab", symbol: "arrow.uturn.backward",
        shortcuts: Everywhere(Character("t", Command | Shift)), menuTitle: "Reopen Closed Tab", paletteRest: 2,
        availableWhen: (facts, _) => facts.HasArchivedTabs, reservedFromPages: true,
        perform: run => {
            if (run.WindowId is { } windowId && run.ShownSpace is { } space)
                run.TryCommit(new ReopenClosedTab(run.WorkspaceId, windowId, space.Id));
        });

    // Clear keeps the tab the window shows. It is still stored under the name
    // it had when it cleared every open tab, since overrides are keyed by it.
    public static readonly ShortcutCommand ClearOtherTabs = new(Kinds.ClearOtherTabs, name: "clearUnpinnedTabs",
        ShortcutSection.Tabs, title: "Clear Other Tabs", symbol: "sparkles",
        shortcuts: Everywhere(Character("k", Command | Shift)), searchTerms: "clean archive unpinned open tabs",
        perform: run => {
            if (run.WindowId is { } windowId && run.ShownSpace is { } space) {
                var clearId = run.NextId();
                if (run.TryCommit(new ClearCurrentTabs(run.WorkspaceId, windowId, space.Id, clearId, KeepsShownTab: true))
                    && !run.App.Device.Platform.Tabs.PreparesTabDismissal)
                    run.Request(new OfferClearUndo(space.Id, clearId));
            }
        });

    // The Mac gives ⌘E to opening extensions and moves archiving a modifier up.
    public static readonly ShortcutCommand ArchiveTab = new(Kinds.ArchiveTab, name: "archiveTab", ShortcutSection.Tabs,
        title: "Archive Tab", symbol: "archivebox",
        shortcuts: [
            new(DevicePlatform.Desktop, Character("e", Command | Shift), YieldsToOverrides: true),
            new(DevicePlatform.Mobile, Character("e", Command), YieldsToOverrides: false),
            new(DevicePlatform.Windows, Character("e", Command | Shift), YieldsToOverrides: false)
        ],
        availableWhen: (facts, _) => facts.ShownTab is { IsStartPage: false } shown && !shown.Placement.IsDurable,
        perform: run => {
            if (run.WindowId is { } windowId && run.ShownSpace is { } space && run.ShownTab is { IsStartPage: false } tab
                && !tab.Placement.IsDurable) {
                run.TryCommit(new CloseTab(run.WorkspaceId, windowId, space.Id, tab.Id));
            }
        });

    // Windows' browsers move between tabs with Ctrl+PgUp and Ctrl+PgDn.
    public static readonly ShortcutCommand PreviousTab = new(Kinds.PreviousTab, name: "previousTab", ShortcutSection.Tabs,
        title: "Previous Tab", symbol: "chevron.up",
        shortcuts: ElseOnWindows(Special(ShortcutSpecialKey.UpArrow, Command | Option), Special(ShortcutSpecialKey.PageUp, Command)),
        searchTerms: "switch cycle tabs up down arrow", reservedFromPages: true,
        perform: run => {
            if (run.WindowId is { } windowId) run.CommitWindow(new ShowAdjacentTab(windowId, AdjacentDirection.Previous));
        });

    public static readonly ShortcutCommand NextTab = new(Kinds.NextTab, name: "nextTab", ShortcutSection.Tabs,
        title: "Next Tab", symbol: "chevron.down",
        shortcuts: ElseOnWindows(Special(ShortcutSpecialKey.DownArrow, Command | Option), Special(ShortcutSpecialKey.PageDown, Command)),
        searchTerms: "switch cycle tabs up down arrow", reservedFromPages: true,
        perform: run => {
            if (run.WindowId is { } windowId) run.CommitWindow(new ShowAdjacentTab(windowId, AdjacentDirection.Next));
        });

    // The Mac's ⌃Tab is Ctrl+Tab on Windows, whose Windows key and Tab is the system's.
    public static readonly ShortcutCommand MostRecentTab = new(Kinds.MostRecentTab, name: "mostRecentTab",
        ShortcutSection.Tabs, title: "Most Recent Tab", symbol: "arrow.left.arrow.right",
        shortcuts: ElseOnWindows(Special(ShortcutSpecialKey.Tab, Control), Special(ShortcutSpecialKey.Tab, Command)),
        searchTerms: "toggle recent switch tabs", reservedFromPages: true, recentTabDirection: AdjacentDirection.Next,
        perform: run => {
            if (run.WindowId is { } windowId) run.CommitWindow(new ShowMostRecentTab(windowId));
        });

    public static readonly ShortcutCommand MostRecentTabBackward = new(Kinds.MostRecentTabBackward,
        name: "mostRecentTabBackward", ShortcutSection.Tabs, title: "Most Recent Tab Backward",
        symbol: "arrow.left.arrow.right",
        shortcuts: [
            .. ApplePlatforms.Select(platform =>
                new ShortcutDefault(platform, Special(ShortcutSpecialKey.Tab, Control | Shift), YieldsToOverrides: true)),
            new(DevicePlatform.Windows, Special(ShortcutSpecialKey.Tab, Command | Shift), YieldsToOverrides: false)
        ],
        searchTerms: "toggle recent switch tabs oldest back", reservedFromPages: true,
        recentTabDirection: AdjacentDirection.Previous,
        perform: run => {
            if (run.WindowId is { } windowId) run.CommitWindow(new ShowLeastRecentTab(windowId));
        });

    public static readonly ShortcutCommand SelectTab1 = SelectingTab(name: "selectTab1", number: 1);
    public static readonly ShortcutCommand SelectTab2 = SelectingTab(name: "selectTab2", number: 2);
    public static readonly ShortcutCommand SelectTab3 = SelectingTab(name: "selectTab3", number: 3);
    public static readonly ShortcutCommand SelectTab4 = SelectingTab(name: "selectTab4", number: 4);
    public static readonly ShortcutCommand SelectTab5 = SelectingTab(name: "selectTab5", number: 5);
    public static readonly ShortcutCommand SelectTab6 = SelectingTab(name: "selectTab6", number: 6);
    public static readonly ShortcutCommand SelectTab7 = SelectingTab(name: "selectTab7", number: 7);
    public static readonly ShortcutCommand SelectTab8 = SelectingTab(name: "selectTab8", number: 8);
    public static readonly ShortcutCommand SelectTab9 = SelectingTab(name: "selectTab9", number: 9);

    public static readonly ShortcutCommand SplitWithNextTab = new(Kinds.SplitWithNextTab, name: "splitWithNextTab",
        ShortcutSection.Tabs, title: "Split With Next Tab", symbol: "rectangle.split.2x1",
        searchTerms: "split view cards side by side columns",
        supportedOn: platform => platform.SupportsSplitView,
        availableWhen: (facts, _) => facts.HasSplitCandidate,
        perform: run => {
            if (run.Window is { } window && run.Workspace is { } workspace && run.ShownSpace is { } space
                && run.ShownTab is { } tab && space.SplitCandidate(tab.Id) is { } candidate) {
                run.TryCommit(new JoinSplit(workspace.WorkspaceId, window.Id, space.Id, candidate, tab.Id, Index: null));
            }
        });

    // ⌃⌘←/→ is the one arrow pair left free: ⌥⌘←/→ switch Spaces and ⌥⌘↑/↓ tabs.
    // Splitting a single card stays menu-only because ⌘⇧+ collides with
    // zoom and ⌘W already closes the focused card. On Windows the same keys
    // move between virtual desktops, so the cards there wait for keys a
    // person chooses.
    public static readonly ShortcutCommand FocusNextSplitCard = new(Kinds.FocusNextSplitCard, name: "focusNextSplitCard",
        ShortcutSection.Tabs, title: "Focus Next Split Card", symbol: "rectangle.righthalf.filled",
        shortcuts: ElseOnWindows(Special(ShortcutSpecialKey.RightArrow, Control | Command), windows: null),
        searchTerms: "split view cards focus cycle left right arrow",
        supportedOn: platform => platform.SupportsSplitView,
        availableWhen: ShowingSplit, whenPageUsesKeys: ShortcutPreference.UseBoth,
        perform: run => ShownSplit.Of(run)?.Focus(AdjacentDirection.Next, run));

    public static readonly ShortcutCommand FocusPreviousSplitCard = new(Kinds.FocusPreviousSplitCard,
        name: "focusPreviousSplitCard", ShortcutSection.Tabs, title: "Focus Previous Split Card",
        symbol: "rectangle.lefthalf.filled",
        shortcuts: ElseOnWindows(Special(ShortcutSpecialKey.LeftArrow, Control | Command), windows: null),
        searchTerms: "split view cards focus cycle left right arrow",
        supportedOn: platform => platform.SupportsSplitView,
        availableWhen: ShowingSplit, whenPageUsesKeys: ShortcutPreference.UseBoth,
        perform: run => ShownSplit.Of(run)?.Focus(AdjacentDirection.Previous, run));

    public static readonly ShortcutCommand RemoveTabFromSplit = new(Kinds.RemoveTabFromSplit, name: "removeTabFromSplit",
        ShortcutSection.Tabs, title: "Remove Tab From Split", symbol: "minus.rectangle",
        searchTerms: "split view card remove leave unsplit",
        supportedOn: platform => platform.SupportsSplitView,
        availableWhen: ShowingSplit,
        perform: run => {
            if (run.ShownSpace is { } space && run.ShownTab is { } tab)
                run.TryCommit(new LeaveSplit(run.WorkspaceId, space.Id, tab.Id));
        });

    public static readonly ShortcutCommand SeparateSplitTabs = new(Kinds.SeparateSplitTabs, name: "separateSplitTabs",
        ShortcutSection.Tabs, title: "Separate All Tabs", symbol: "rectangle.split.2x1.slash",
        shortcuts: ElseOnWindows(Character("u", Command | Option), windows: null),
        searchTerms: "split view break up unsplit separate cards",
        supportedOn: platform => platform.SupportsSplitView,
        availableWhen: ShowingSplit, whenPageUsesKeys: ShortcutPreference.UseBoth,
        perform: run => {
            if (run.ShownSpace is { } space && run.ShownTab is { SplitGroupId: { } groupId })
                run.TryCommit(new DissolveSplit(run.WorkspaceId, space.Id, groupId));
        });

    // A fixed-direction arrow, not a mirroring backward or forward one: the
    // command names a side of the screen, and it still names that side in a
    // right-to-left layout. ⇧⌘←/→ shadows extend-selection only while a split
    // is on screen; the menu items carrying it are disabled otherwise. Which
    // way a card can move depends on the layout's direction, which the shell
    // passes in `CommandContext.LayoutDirection`.
    public static readonly ShortcutCommand MoveSplitCardLeft = new(Kinds.MoveSplitCardLeft, name: "moveSplitCardLeft",
        ShortcutSection.Tabs, title: "Move Split Card Left", symbol: "arrow.left.square",
        shortcuts: Everywhere(Special(ShortcutSpecialKey.LeftArrow, Command | Shift)),
        searchTerms: "split view cards move reorder rearrange left right arrow",
        supportedOn: platform => platform.SupportsSplitView, availableWhen: ShowingSplit,
        perform: run => ShownSplit.Of(run)?.Move(run.LayoutDirection.LeftOffset, run));

    public static readonly ShortcutCommand MoveSplitCardRight = new(Kinds.MoveSplitCardRight, name: "moveSplitCardRight",
        ShortcutSection.Tabs, title: "Move Split Card Right", symbol: "arrow.right.square",
        shortcuts: Everywhere(Special(ShortcutSpecialKey.RightArrow, Command | Shift)),
        searchTerms: "split view cards move reorder rearrange left right arrow",
        supportedOn: platform => platform.SupportsSplitView, availableWhen: ShowingSplit,
        perform: run => ShownSplit.Of(run)?.Move(run.LayoutDirection.RightOffset, run));

    // It came after people could customize, so it waits for the keys a person chooses.
    public static readonly ShortcutCommand ToggleSelectedTabSaved = new(Kinds.ToggleSelectedTabSaved,
        name: "toggleSelectedTabSaved", ShortcutSection.Tabs, title: "Save or Unsave Current Tab", symbol: "bookmark",
        searchTerms: "saved tabs keep bookmark unsave current", menuTitle: "Save or Unsave Tab",
        availableWhen: (facts, _) => facts.ShownTab is { IsStartPage: false },
        whenPageUsesKeys: ShortcutPreference.UseBoth,
        perform: run => {
            if (run.Workspace is not { } workspace || run.ShownSpace is not { } space
                || run.ShownTab is not { IsStartPage: false } tab) {
                return;
            }
            var destination = tab.Placement == TabPlacement.Saved ? TabPlacement.Current : TabPlacement.Saved;
            run.TryCommit(new MoveTab(workspace.WorkspaceId, space.Id, tab.Id, destination, FolderId: null, BeforeTabId: null,
                LeavesSplit: false));
        });

    // Clear with Option: it archives the shown tab too. It came after people
    // could customize, so it yields to keys someone already chose.
    public static readonly ShortcutCommand ClearAllTabs = new(Kinds.ClearAllTabs, name: "clearAllTabs", ShortcutSection.Tabs,
        title: "Clear All Tabs", symbol: "sparkles",
        shortcuts: [.. DevicePlatform.All.Select(platform =>
            new ShortcutDefault(platform, Character("k", Command | Shift | Option), YieldsToOverrides: true))],
        searchTerms: "clean archive unpinned open tabs every current", optionAlternate: true,
        perform: run => {
            if (run.WindowId is { } windowId && run.ShownSpace is { } space) {
                var clearId = run.NextId();
                if (run.TryCommit(new ClearCurrentTabs(run.WorkspaceId, windowId, space.Id, clearId, KeepsShownTab: false))
                    && !run.App.Device.Platform.Tabs.PreparesTabDismissal)
                    run.Request(new OfferClearUndo(space.Id, clearId));
            }
        });

    // A pinned or saved tab that has wandered goes back to its saved address.
    // Pages report navigations without republishing the window, so the
    // platform checks the live tab. It came after people could customize, so
    // it waits for the keys a person chooses.
    public static readonly ShortcutCommand ReturnToSavedAddress = new(Kinds.ReturnToSavedAddress,
        name: "returnToSavedAddress", ShortcutSection.Tabs, title: "Return to Saved URL", symbol: "arrow.uturn.backward",
        searchTerms: "reset tab original pinned saved home address",
        availableWhen: (facts, _) => facts.ShownTab is { SavedAddress: not null },
        whenPageUsesKeys: ShortcutPreference.UseBoth, waitsInPaletteUntilAvailable: true,
        perform: ReturnSelectedTabToSavedAddress);

    #endregion

    #region Actions - Tabs

    /// ⌘1–⌘9 select the Nth stop of the shown Space's sidebar.
    private static ShortcutCommand SelectingTab(string name, int number) => new(Kinds.SelectNumbered, name, ShortcutSection.Tabs,
        title: "Select Tab %lld", symbol: "square.on.square",
        perform: run => NumberedSelectionTarget.Tab.Select(run, number),
        shortcuts: Everywhere(Character(Digit(number), Command)),
        selects: NumberedSelectionTarget.Tab, number: number, offersInPalette: false, whenPageUsesKeys: ShortcutPreference.UseBoth);

    private static bool ShowingSplit(WindowCommandFacts facts, CommandPageFacts? _) => facts.CardCount > 1;

    /// Returns a saved or pinned tab that has wandered back to its saved
    /// address, loading it in the hosted page when one is open.
    private static void ReturnSelectedTabToSavedAddress(CommandExecution run) {
        if (run.Window is not { } window || run.Workspace is not { } workspace || run.ShownSpace is not { } space
            || run.ShownTab is not { SavedAddress: { } savedUrl } tab) {
            return;
        }
        if (!new CanReturnToSavedAddress(workspace.WorkspaceId, window.Id, space.Id, tab.Id).Answer(run.App).ChangesPage) {
            return;
        }
        if (!run.TryCommit(new ReturnToSavedAddress(workspace.WorkspaceId, space.Id, tab.Id))) return;
        if (run.ShownPage is { } page && page.TabId == tab.Id && page.Live.PendingUrl != savedUrl
            && run.App.Pages.Shown(page.Page) is { } hosting && hosting.ProfileId == page.ProfileId) {
            run.CommitPage(new LoadAddress(page.Id, savedUrl));
        }
    }

    #endregion
}

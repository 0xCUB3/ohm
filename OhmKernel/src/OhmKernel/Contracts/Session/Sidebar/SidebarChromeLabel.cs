namespace OhmKernel.Contracts;

/// The fixed words the sidebar, its pickers, its rename controls, its resize
/// and scroll controls, and its Split View headers show and speak, apart from
/// what `SidebarLabel` and menus already name. Each member's `Text` matches the
/// Mac's String Catalog key verbatim where the Mac shows the same words, `%@`
/// standing for a name. A label travels as its index in `All`, so `All` is
/// append-only.
public sealed class SidebarChromeLabel {
    #region Static Variables

    /// What assistive technologies call the Space header button that expands or
    /// collapses a Space's saved tabs, as `BrowserSpaceHeader` speaks it.
    public static readonly SidebarChromeLabel SavedTabsLabel = new(name: "savedTabsLabel", text: "%@ saved tabs");

    /// What assistive technologies say the Space header button does while its
    /// saved tabs are expanded.
    public static readonly SidebarChromeLabel CollapsesSavedTabs = new(name: "collapsesSavedTabs",
        text: "Collapses saved tabs");

    /// What assistive technologies say the Space header button does while its
    /// saved tabs are collapsed.
    public static readonly SidebarChromeLabel ExpandsSavedTabs = new(name: "expandsSavedTabs",
        text: "Expands saved tabs");

    /// What assistive technologies call the lock glyph beside a Space requiring
    /// authentication, as `BrowserSpaceHeader` speaks it.
    public static readonly SidebarChromeLabel PrivateSpace = new(name: "privateSpace", text: "Private Space");

    /// The tooltip and accessible name of the Space header's ellipsis button,
    /// as `BrowserSpaceHeaderActionsMenu` labels it.
    public static readonly SidebarChromeLabel SpaceActions = new(name: "spaceActions", text: "Space Actions");

    /// The sidebar toggle button while the sidebar is docked, as
    /// `BrowserSidebarToggleAction.hide` names it.
    public static readonly SidebarChromeLabel HideSidebar = new(name: "hideSidebar", text: "Hide Sidebar");

    /// The sidebar toggle button while the sidebar floats or hides, as
    /// `BrowserSidebarToggleAction.dock` names it.
    public static readonly SidebarChromeLabel DockSidebar = new(name: "dockSidebar", text: "Dock Sidebar");

    /// The color picker title for a group, as `BrowserFolderKind.group` names it.
    public static readonly SidebarChromeLabel GroupColor = new(name: "groupColor", text: "Group Color");

    /// The color picker title for a folder, as `BrowserFolderKind.folder` names it.
    public static readonly SidebarChromeLabel FolderColor = new(name: "folderColor", text: "Folder Color");

    /// The icon picker title for a folder, as `BrowserFolderGroupSurface` names it.
    public static readonly SidebarChromeLabel FolderIcon = new(name: "folderIcon", text: "Folder Icon");

    /// The reset button that restores a folder's default icon.
    public static readonly SidebarChromeLabel UseFolderIcon = new(name: "useFolderIcon", text: "Use Folder Icon");

    /// The icon picker title for a tab, as `BrowserSidebarTabRowContent` names it.
    public static readonly SidebarChromeLabel TabIcon = new(name: "tabIcon", text: "Tab Icon");

    /// The reset button that restores a tab's website icon.
    public static readonly SidebarChromeLabel UseWebsiteIcon = new(name: "useWebsiteIcon", text: "Use Website Icon");

    /// The placeholder and accessible name of a tab's rename field, as
    /// `BrowserSidebarTabRenameField` prompts.
    public static readonly SidebarChromeLabel TabName = new(name: "tabName", text: "Tab Name");

    /// The placeholder and accessible name of a group's rename field.
    public static readonly SidebarChromeLabel GroupName = new(name: "groupName", text: "Group Name");

    /// The placeholder and accessible name of a folder's rename field.
    public static readonly SidebarChromeLabel FolderName = new(name: "folderName", text: "Folder Name");

    /// The label of the Split View drop column placeholder, as
    /// `BrowserSplitPlaceholderCard` shows it.
    public static readonly SidebarChromeLabel AddToSplitView = new(name: "addToSplitView", text: "Add to Split View");

    /// What assistive technologies call the row of Split View columns, as
    /// `BrowserSplitColumnsView` labels it.
    public static readonly SidebarChromeLabel SplitViewColumns = new(name: "splitViewColumns",
        text: "Split View Columns");

    /// What assistive technologies say a collapsed Split View header does.
    public static readonly SidebarChromeLabel ExpandsSplitView = new(name: "expandsSplitView",
        text: "Expands this Split View");

    /// What assistive technologies say an expanded Split View header does.
    public static readonly SidebarChromeLabel CollapsesSplitView = new(name: "collapsesSplitView",
        text: "Collapses this Split View");

    /// The tooltip and accessible name of a Split View header's ellipsis button.
    public static readonly SidebarChromeLabel SplitViewActions = new(name: "splitViewActions",
        text: "Split View actions");

    /// The color picker title for a Split View, as `BrowserSidebarSplitGroupRow`
    /// names it.
    public static readonly SidebarChromeLabel SplitViewColor = new(name: "splitViewColor", text: "Split View Color");

    /// The reset button that restores a Split View's default color.
    public static readonly SidebarChromeLabel UseDefaultColor = new(name: "useDefaultColor", text: "Use Default Color");

    /// The icon picker title for a Split View, as `BrowserSidebarSplitGroupHeader`
    /// names it.
    public static readonly SidebarChromeLabel SplitViewIcon = new(name: "splitViewIcon", text: "Split View Icon");

    /// The reset button that restores a Split View's stacked member icons.
    public static readonly SidebarChromeLabel UseStackedIcons = new(name: "useStackedIcons", text: "Use Stacked Icons");

    /// The placeholder and accessible name of a Split View header's rename field.
    public static readonly SidebarChromeLabel SplitViewName = new(name: "splitViewName", text: "Split View Name");

    /// What assistive technologies call the sidebar's scroll-down bubble, as
    /// `SidebarScrollAffordance` labels it.
    public static readonly SidebarChromeLabel ShowMoreTabs = new(name: "showMoreTabs", text: "Show more tabs");

    /// What assistive technologies call the sidebar's resize handle, as
    /// `BrowserSidebarResizeHandle` labels it.
    public static readonly SidebarChromeLabel ResizeSidebar = new(name: "resizeSidebar", text: "Resize Sidebar");

    /// The dialog title when renaming a pinned tab, as `PinnedTabGridContent`
    /// titles its alert.
    public static readonly SidebarChromeLabel RenameTab = new(name: "renameTab", text: "Rename Tab");

    /// The secondary button that dismisses a sidebar rename dialog without saving.
    public static readonly SidebarChromeLabel Cancel = new(name: "cancel", text: "Cancel");

    /// The tooltip of a saved folder header's unload-all button, as
    /// `BrowserFolderCloseAllButton` titles it.
    public static readonly SidebarChromeLabel UnloadAllTabs = new(name: "unloadAllTabs", text: "Unload All Tabs");

    /// The tooltip of a current folder or group header's archive-all button, as
    /// `BrowserFolderCloseAllButton` titles it.
    public static readonly SidebarChromeLabel ArchiveAllTabs = new(name: "archiveAllTabs", text: "Archive All Tabs");

    /// What assistive technologies call a saved folder header's unload-all
    /// button, naming the folder, as `BrowserFolderCloseAllButton` labels it.
    public static readonly SidebarChromeLabel UnloadAllTabsIn = new(name: "unloadAllTabsIn", text: "Unload All Tabs in %@");

    /// What assistive technologies call a current folder or group header's
    /// archive-all button, naming it, as `BrowserFolderCloseAllButton` labels it.
    public static readonly SidebarChromeLabel ArchiveAllTabsIn = new(name: "archiveAllTabsIn", text: "Archive All Tabs in %@");

    /// What a tab's sound badge says while its page plays sound, as
    /// `BrowserTabStatusMark.playing` titles it.
    public static readonly SidebarChromeLabel PlayingAudio = new(name: "playingAudio", text: "Playing Audio");

    /// What a tab's sound badge says while its page plays with its sound muted.
    public static readonly SidebarChromeLabel MutedAudio = new(name: "mutedAudio", text: "Muted");

    /// What pressing a playing tab's badge does, as `BrowserTabStatusAction.mute` names it.
    public static readonly SidebarChromeLabel MuteTab = new(name: "muteTab", text: "Mute Tab");

    /// What pressing a muted tab's badge does.
    public static readonly SidebarChromeLabel UnmuteTab = new(name: "unmuteTab", text: "Unmute Tab");

    /// What a shared tab's mark says, and what the tab sharing the window says,
    /// as `BrowserTabStatusMark` names them.
    public static readonly SidebarChromeLabel SharedTab = new(name: "sharedTab", text: "Shared");
    public static readonly SidebarChromeLabel SharingTab = new(name: "sharingTab", text: "Sharing a Tab");

    /// The sidebar landmark and its pinned tab collection.
    public static readonly SidebarChromeLabel Tabs = new(name: "tabs", text: "Tabs");
    public static readonly SidebarChromeLabel PinnedTabs = new(name: "pinnedTabs", text: "Pinned Tabs");
    public static readonly SidebarChromeLabel Pinned = new(name: "pinned", text: "Pinned");

    /// A tab's resident state, as BrowserChromeAccessibility speaks it.
    public static readonly SidebarChromeLabel Loaded = new(name: "loaded", text: "Loaded");
    public static readonly SidebarChromeLabel NotLoaded = new(name: "notLoaded", text: "Not loaded");

    /// The address editor and navigation toolbar.
    public static readonly SidebarChromeLabel AddressAndSearch = new(name: "addressAndSearch", text: "Address and search");
    public static readonly SidebarChromeLabel Navigation = new(name: "navigation", text: "Navigation");

    /// The widget deck, its stepper, and the stepper's individual card choices.
    public static readonly SidebarChromeLabel SidebarWidgets = new(name: "sidebarWidgets", text: "Sidebar Widgets");
    public static readonly SidebarChromeLabel ChooseSidebarWidget = new(name: "chooseSidebarWidget",
        text: "Choose sidebar widget");
    public static readonly SidebarChromeLabel SidebarWidgetChoice = new(name: "sidebarWidgetChoice", text: "Widget %lld, %@");

    /// The names of the tab row's trailing button, including the tab's title.
    public static readonly SidebarChromeLabel CloseNamedTab = new(name: "closeNamedTab", text: "Close %@");
    public static readonly SidebarChromeLabel UnloadNamedTab = new(name: "unloadNamedTab", text: "Unload %@");
    public static readonly SidebarChromeLabel DeleteNamedTab = new(name: "deleteNamedTab", text: "Delete %@");

    /// The tooltip and accessible name of the header's folder or group menu.
    public static readonly SidebarChromeLabel FolderActions = new(name: "folderActions", text: "Folder actions");
    public static readonly SidebarChromeLabel GroupActions = new(name: "groupActions", text: "Group actions");

    /// The close button in BrowserExtensionSidePanelCard.
    public static readonly SidebarChromeLabel CloseSidePanel = new(name: "closeSidePanel", text: "Close Side Panel");

    /// The accessible name of the extension panel card.
    public static readonly SidebarChromeLabel ExtensionSidePanel = new(name: "extensionSidePanel",
        text: "Extension side panel: %@");

    /// The separator attached to the panel card.
    public static readonly SidebarChromeLabel ResizeSidePanel = new(name: "resizeSidePanel", text: "Resize Side Panel");

    /// The notice when the engine cannot open a panel for the current page.
    public static readonly SidebarChromeLabel SidePanelUnavailable = new(name: "sidePanelUnavailable",
        text: "This extension's side panel is unavailable on this page.");

    /// The notice for a panel request from a Quick Window, as ChromiumComposition uses.
    public static readonly SidebarChromeLabel SidePanelNeedsMainWindow = new(name: "sidePanelNeedsMainWindow",
        text: "Side panels open in the main window. Open this page there to use it.");

    /// Every label, in the order their wire tags count.
    public static IReadOnlyList<SidebarChromeLabel> All { get; } = [
        SavedTabsLabel, CollapsesSavedTabs, ExpandsSavedTabs, PrivateSpace, SpaceActions, HideSidebar, DockSidebar,
        GroupColor, FolderColor, FolderIcon, UseFolderIcon, TabIcon, UseWebsiteIcon, TabName, GroupName, FolderName,
        AddToSplitView, SplitViewColumns, ExpandsSplitView, CollapsesSplitView, SplitViewActions, SplitViewColor,
        UseDefaultColor, SplitViewIcon, UseStackedIcons, SplitViewName, ShowMoreTabs, ResizeSidebar, RenameTab, Cancel,
        UnloadAllTabs, ArchiveAllTabs, UnloadAllTabsIn, ArchiveAllTabsIn,
        PlayingAudio, MutedAudio, MuteTab, UnmuteTab, SharedTab, SharingTab,
        Tabs, PinnedTabs, Pinned, Loaded, NotLoaded, AddressAndSearch, Navigation,
        SidebarWidgets, ChooseSidebarWidget, SidebarWidgetChoice,
        CloseNamedTab, UnloadNamedTab, DeleteNamedTab, FolderActions, GroupActions,
        CloseSidePanel, ExtensionSidePanel, ResizeSidePanel, SidePanelUnavailable, SidePanelNeedsMainWindow
    ];

    #endregion

    #region Variables

    /// The label's stored spelling, which names it at the wire boundary.
    public string Name { get; }

    /// The English words, which are also their catalog key.
    [Localized(AllowsFormat = true)]
    public string Text { get; }

    #endregion

    #region Constructors

    private SidebarChromeLabel(string name, string text) {
        Name = name;
        Text = text;
    }

    #endregion

    #region Actions - Lookup

    /// The label `name` spells, or null for one this build does not know.
    public static SidebarChromeLabel? Named(string? name) => All.FirstOrDefault(label => label.Name == name);

    #endregion
}

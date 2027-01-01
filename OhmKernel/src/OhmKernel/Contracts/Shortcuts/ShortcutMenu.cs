namespace OhmKernel.Contracts;

/// A menu of the menu bar that holds Ohm's commands: its title and its
/// commands in groups, first to last, which a platform separates. Every
/// command sits in exactly one group, so each has a menu item, and a platform
/// whose shortcuts run through its menus runs every chord. Menus are listed in
/// the order the menu bar shows them; a platform adds its own standard menus
/// and items around them, such as the application menu, text editing, window
/// management and help. `All` is append-only.
public sealed class ShortcutMenu {
    #region Static Variables

    public static readonly ShortcutMenu File = new(name: "file", title: "File", symbol: "doc", groups: [
        [ShortcutCommand.NewWindow, ShortcutCommand.NewBlankWindow, ShortcutCommand.NewTab, ShortcutCommand.NewQuickWindow,
            ShortcutCommand.NewPrivateWindow, ShortcutCommand.OpenPageInPrivateWindow],
        [ShortcutCommand.OpenFile],
        [ShortcutCommand.CloseTabOrWindow, ShortcutCommand.CloseWindow],
        [ShortcutCommand.PrintPage]
    ]);
    public static readonly ShortcutMenu View = new(name: "view", title: "View", symbol: "eye", groups: [
        [ShortcutCommand.ToggleSidebar, ShortcutCommand.ToggleReaderFocus, ShortcutCommand.CollapseAllFolders,
            ShortcutCommand.ToggleTranslationToolbar],
        [ShortcutCommand.ShowHistory, ShortcutCommand.ShowArchive, ShortcutCommand.ShowDownloads],
        [ShortcutCommand.ToggleAskPanel, ShortcutCommand.OpenAsk, ShortcutCommand.AskAboutPage]
    ]);
    public static readonly ShortcutMenu Navigate = new(name: "navigate", title: "Navigate", symbol: "safari", groups: [
        [ShortcutCommand.OpenLocation, ShortcutCommand.ToggleCommandBar],
        [ShortcutCommand.Back, ShortcutCommand.Forward, ShortcutCommand.ReloadPage, ShortcutCommand.StopLoading,
            ShortcutCommand.ReloadFromOrigin]
    ]);
    public static readonly ShortcutMenu Tabs = new(name: "tabs", title: "Tabs", symbol: "square.on.square", groups: [
        [ShortcutCommand.ToggleSelectedTabPinned, ShortcutCommand.ToggleSelectedTabSaved,
            ShortcutCommand.ReturnToSavedAddress, ShortcutCommand.DuplicateTab, ShortcutCommand.ReopenClosedTab,
            ShortcutCommand.ClearOtherTabs, ShortcutCommand.ClearAllTabs, ShortcutCommand.ArchiveTab],
        [ShortcutCommand.PreviousTab, ShortcutCommand.NextTab, ShortcutCommand.MostRecentTab,
            ShortcutCommand.MostRecentTabBackward],
        [ShortcutCommand.SplitWithNextTab, ShortcutCommand.FocusNextSplitCard, ShortcutCommand.FocusPreviousSplitCard,
            ShortcutCommand.MoveSplitCardLeft, ShortcutCommand.MoveSplitCardRight, ShortcutCommand.RemoveTabFromSplit,
            ShortcutCommand.SeparateSplitTabs],
        Numbered(NumberedSelectionTarget.Tab)
    ]);
    public static readonly ShortcutMenu Spaces = new(name: "spaces", title: "Spaces", symbol: "rectangle.3.group", groups: [
        [ShortcutCommand.PreviousSpace, ShortcutCommand.NextSpace],
        Numbered(NumberedSelectionTarget.Space)
    ]);
    public static readonly ShortcutMenu Page = new(name: "page", title: "Page", symbol: "globe", groups: [
        [ShortcutCommand.ToggleReaderMode, ShortcutCommand.ToggleContentBlocking, ShortcutCommand.BlockElement,
            ShortcutCommand.ShowBlockedElements],
        [ShortcutCommand.TogglePictureInPicture, ShortcutCommand.OpenNextExtension],
        [ShortcutCommand.FindInPage, ShortcutCommand.FindNext, ShortcutCommand.FindPrevious],
        [ShortcutCommand.ZoomIn, ShortcutCommand.ZoomOut, ShortcutCommand.ActualSize],
        [ShortcutCommand.CopyPageLink, ShortcutCommand.CopyPageLinkAsMarkdown, ShortcutCommand.CopyPageTitle,
            ShortcutCommand.ShowPageQRCode, ShortcutCommand.SharePage, ShortcutCommand.ExportPDF, ShortcutCommand.SaveWebArchive,
            ShortcutCommand.CapturePage],
        [ShortcutCommand.ClearSiteCookies, ShortcutCommand.ClearSiteCache]
    ]);
    public static readonly ShortcutMenu Develop = new(name: "develop", title: "Develop", symbol: "hammer", groups: [
        [ShortcutCommand.ToggleDeveloperToolbar],
        [ShortcutCommand.ShowWebInspector]
    ]);

    public static IReadOnlyList<ShortcutMenu> All { get; } = [File, View, Navigate, Tabs, Spaces, Page, Develop];

    #endregion

    #region Variables

    public string Name { get; }

    /// What the menu bar calls the menu.
    [Localized]
    public string Title { get; }

    /// The SF Symbol beside the menu where a menu holds it as a submenu.
    public string Symbol { get; }

    /// The menu's commands in groups, first to last. A platform separates the
    /// groups and leaves out what the device does not offer.
    public IReadOnlyList<IReadOnlyList<ShortcutCommand>> Groups { get; }

    #endregion

    #region Constructors

    private ShortcutMenu(string name, string title, string symbol, IReadOnlyList<IReadOnlyList<ShortcutCommand>> groups) {
        Name = name;
        Title = title;
        Symbol = symbol;
        Groups = groups;
    }

    #endregion

    #region Actions - Lookup

    public static ShortcutMenu? Named(string? name) => All.FirstOrDefault(menu => menu.Name == name);

    /// The numbered commands that select from `target`, in order.
    private static IReadOnlyList<ShortcutCommand> Numbered(NumberedSelectionTarget target) =>
        [.. ShortcutCommand.All.Where(command => command.Selects == target)];

    #endregion
}

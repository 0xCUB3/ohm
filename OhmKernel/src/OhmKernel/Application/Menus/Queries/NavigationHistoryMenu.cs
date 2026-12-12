using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The menu of a page's back or forward control in the window `WindowId`, as
/// the Mac's `BrowserNavigationHistoryMenuTriggerView` builds it: the pages
/// that way, nearest first, or a note that there are none, then the full
/// history.
public sealed record NavigationHistoryMenu(Guid WindowId, Guid PageId, HistoryMenuDirection Direction) : Query<MenuAnswer> {
    #region Static Variables

    /// The most entries one direction of a page's history lists, nearest first,
    /// matching the Mac's `BrowserNavigationHistoryItem.listedLimit`.
    private const int ListedLimit = 12;

    private static readonly MenuIcon PageIcon = new SymbolMenuIcon("globe");

    #endregion

    #region Actions - Answering

    internal override MenuAnswer Answer(OhmApp app) {
        var entries = Direction.Entries(new PageHistoryEntries(PageId).Answer(app))
            .Take(ListedLimit)
            .Select(Listed)
            .OfType<(Guid Id, string Title)>()
            .ToList();
        var menu = new MenuBuilder();
        if (entries.Count == 0) menu.Add(new MenuNoteRow(Direction.EmptyLabel.Plain(), PageIcon));
        menu.Add(entries.Select(entry => new MenuActionRow(new MenuLiteralTitle(entry.Title), PageIcon,
            new HistoryEntryChoice(PageId, entry.Id))));
        var context = new CommandContext(WindowId, PageId, InterfaceLayoutDirection.LeftToRight);
        return menu.Separator()
            .Add(MenuCommandChoice.Row(app, context, ShortcutCommand.ShowHistory, MenuLabel.ShowFullHistory.Plain()))
            .Build();
    }

    private static (Guid Id, string Title)? Listed(PageHistoryEntry entry) {
        if (!Uri.TryCreate(entry.Url, UriKind.Absolute, out var uri)) return null;
        var title = entry.Title.Trim();
        var label = title.Length > 0 ? title : string.IsNullOrEmpty(uri.Host) ? uri.AbsoluteUri : uri.Host;
        return (entry.Id, label);
    }

    #endregion
}

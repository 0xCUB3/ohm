namespace OhmKernel.Contracts;

/// A kind of thing Ohm's filter lists keep off a page: what one switch in the
/// settings turns on and off, and what Site Controls name as blocked on a
/// site. The switch is only a view of the lists behind it, so nothing but the
/// lists' own choices is ever kept.
///
/// A kind travels as its index in `All`, so `All` is append-only.
public sealed class ContentBlockKind {
    #region Static Variables

    public static readonly ContentBlockKind Ads = new(name: "ads", title: "Ads", symbol: "megaphone",
        FilterListGroup.Ads, isOnByDefault: true);
    public static readonly ContentBlockKind Trackers = new(name: "trackers", title: "Trackers", symbol: "eye.slash",
        FilterListGroup.Privacy, isOnByDefault: true);
    public static readonly ContentBlockKind Scams = new(name: "scams", title: "Malware and scams", symbol: "exclamationmark.shield",
        FilterListGroup.Security, isOnByDefault: true);
    public static readonly ContentBlockKind CookieNotices = new(name: "cookie-notices", title: "Cookie notices",
        symbol: "checklist", FilterListGroup.Annoyances, isOnByDefault: true);
    public static readonly ContentBlockKind Annoyances = new(name: "annoyances", title: "Other annoyances", symbol: "bell.slash",
        FilterListGroup.Annoyances);
    public static readonly ContentBlockKind Popups = new(name: "popups", title: "Pop-ups", symbol: "macwindow.on.rectangle",
        FilterListGroup.Annoyances);
    public static readonly ContentBlockKind AppBanners = new(name: "app-banners", title: "Mobile app banners", symbol: "iphone",
        FilterListGroup.Annoyances, isOnByDefault: true);
    public static readonly ContentBlockKind Social = new(name: "social", title: "Social widgets",
        symbol: "bubble.left.and.bubble.right", FilterListGroup.Annoyances);
    public static readonly ContentBlockKind Chat = new(name: "chat", title: "Chat widgets", symbol: "message",
        FilterListGroup.Annoyances);
    public static readonly ContentBlockKind AI = new(name: "ai", title: "AI features", symbol: "sparkles",
        FilterListGroup.Annoyances);

    public static IReadOnlyList<ContentBlockKind> All { get; } =
        [Ads, Trackers, Scams, CookieNotices, Annoyances, Popups, AppBanners, Social, Chat, AI];

    /// The order the settings show the switches in: what Ohm blocks from the
    /// start, then what may take away something a person wants.
    public static IReadOnlyList<ContentBlockKind> Switches { get; } =
        [Ads, Trackers, Scams, CookieNotices, AppBanners, Popups, Social, Chat, AI, Annoyances];

    #endregion

    #region Variables

    public string Name { get; }

    /// What its switch and Site Controls call the kind.
    [Localized]
    public string Title { get; }

    /// The SF Symbol Site Controls show beside it.
    public string Symbol { get; }

    /// Where the lists its switch turns on and off are.
    public FilterListGroup Group { get; }

    /// Whether Ohm blocks it until the person chooses, as Brave does with its
    /// own defaults and uBlock Origin with all of them but the notices.
    public bool IsOnByDefault { get; }

    #endregion

    #region Constructors

    private ContentBlockKind(string name, string title, string symbol, FilterListGroup group,
        bool isOnByDefault = false) {
        Name = name;
        Title = title;
        Symbol = symbol;
        Group = group;
        IsOnByDefault = isOnByDefault;
    }

    #endregion

    #region Actions - Lists

    /// The lists its switch turns on and off. A regional list blocks ads too,
    /// but goes by its reader's language.
    internal IEnumerable<FilterList> Lists => FilterList.All.Where(list => list.Kind == this && list.Group == Group);

    #endregion
}

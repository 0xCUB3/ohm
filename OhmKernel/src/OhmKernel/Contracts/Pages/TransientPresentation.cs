namespace OhmKernel.Contracts;

/// How a page with no tab presents: a Peek over the tab it opened from, a
/// Quick Window of its own, one of its engine's own pages, such as its
/// feature flags, inside Settings, or an agent's hidden copy, which no
/// window shows. A presentation travels as its index in
/// `All`, so `All` is append-only.
public sealed class TransientPresentation {
    #region Static Variables

    /// A link a Peek opens in a new tab comes to the front, since the Peek is
    /// what the person is looking at.
    public static readonly TransientPresentation Peek = new(name: "peek", opensNewTabsInFront: true, presentsOwnPopups: false);

    /// A link a Quick Window opens in a new tab follows the person's link
    /// preferences.
    public static readonly TransientPresentation QuickWindow = new(name: "quickWindow", opensNewTabsInFront: false,
        presentsOwnPopups: true);

    /// A link an engine's own page in Settings opens in a new tab follows the
    /// person's link preferences.
    public static readonly TransientPresentation Settings = new(name: "settings", opensNewTabsInFront: false,
        presentsOwnPopups: false);

    /// A page an agent explores out of the person's sight. Nothing it does
    /// reaches them: its visits stay out of history, it opens no window, and
    /// a question it asks is declined at once.
    public static readonly TransientPresentation Hidden = new(name: "hidden", opensNewTabsInFront: false,
        presentsOwnPopups: false, isSeen: false);

    public static IReadOnlyList<TransientPresentation> All { get; } = [Peek, QuickWindow, Settings, Hidden];

    #endregion

    #region Variables

    public string Name { get; }

    /// A link the page opens in a new tab always comes to the front.
    public bool OpensNewTabsInFront { get; }

    /// The page's own desktop frame presents the popups it opens.
    internal bool PresentsOwnPopups { get; }

    /// Whether the person sees the page, so its visits are theirs and its
    /// questions can be answered.
    internal bool IsSeen { get; }

    #endregion

    #region Constructors

    private TransientPresentation(string name, bool opensNewTabsInFront, bool presentsOwnPopups, bool isSeen = true) {
        Name = name;
        OpensNewTabsInFront = opensNewTabsInFront;
        PresentsOwnPopups = presentsOwnPopups;
        IsSeen = isSeen;
    }

    #endregion

    #region Actions - Lookup

    public static TransientPresentation? Named(string? name) => All.FirstOrDefault(presentation => presentation.Name == name);

    #endregion
}

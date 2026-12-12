namespace OhmKernel.Contracts;

/// Where a link opened from outside Ohm goes when no route claims it: the
/// Space it opens in, and whether it opens as a Quick Window there.
///
/// Link preferences (`ohm.link-preferences.v1`) spell a destination as its
/// `Name`, so a name never changes. A destination travels as its index in
/// `All`, so `All` is append-only.
public sealed class ExternalLinkDestination {
    #region Static Variables

    public static readonly ExternalLinkDestination MostRecentSpace = new(name: "mostRecentSpace", title: "Most Recent Space",
        opensQuickWindow: false, space: (_, _, context) => context.Fallback());

    /// A Quick Window on the Space remembered for the link's site, when the
    /// preferences remember one and it can open; a tab in the most recent
    /// Space where the platform opens no Quick Windows.
    public static readonly ExternalLinkDestination QuickWindow = new(name: "quickWindow", title: "Quick Window",
        opensQuickWindow: true, withoutQuickWindows: () => MostRecentSpace, space: (preferences, remembered, context) =>
            preferences.RemembersSpaceBySite && remembered is { } site && context.IsAvailable(site) ? site : context.Fallback());

    /// The Space the person chose, when it can open.
    public static readonly ExternalLinkDestination ChosenSpace = new(name: "chosenSpace", title: "Chosen Space",
        opensQuickWindow: false, asksForSpace: true, space: (preferences, _, context) =>
            preferences.DestinationSpaceId is { } chosen && context.IsAvailable(chosen) ? chosen : context.Fallback());

    public static IReadOnlyList<ExternalLinkDestination> All { get; } = [QuickWindow, MostRecentSpace, ChosenSpace];

    #endregion

    #region Variables

    public string Name { get; }

    /// What the link settings call the destination.
    [Localized]
    public string Title { get; }

    public bool OpensQuickWindow { get; }

    /// The link settings ask which Space the destination opens.
    public bool AsksForSpace { get; }

    private readonly Func<LinkPreferences, Guid?, LinkRoutingContext, Guid> space;

    /// The destination a link sent here opens as on a platform with no Quick
    /// Windows.
    private readonly Func<ExternalLinkDestination> withoutQuickWindows;

    #endregion

    #region Constructors

    private ExternalLinkDestination(string name, string title, bool opensQuickWindow,
        Func<LinkPreferences, Guid?, LinkRoutingContext, Guid> space, bool asksForSpace = false,
        Func<ExternalLinkDestination>? withoutQuickWindows = null) {
        Name = name;
        Title = title;
        OpensQuickWindow = opensQuickWindow;
        AsksForSpace = asksForSpace;
        this.space = space;
        this.withoutQuickWindows = withoutQuickWindows ?? (() => this);
    }

    #endregion

    #region Actions - Lookup

    public static ExternalLinkDestination? Named(string? name) => All.FirstOrDefault(destination => destination.Name == name);

    #endregion

    #region Actions - Platforms

    /// The destination as a link sent to it opens on `platform`: itself, or,
    /// where the platform opens no Quick Windows, the destination it opens as
    /// instead, a tab in the most recent Space, as Windows opens one.
    internal ExternalLinkDestination OpeningOn(DevicePlatform platform) {
        ArgumentNullException.ThrowIfNull(platform);
        return platform.SupportsQuickWindows ? this : withoutQuickWindows();
    }

    #endregion

    #region Actions - Routing

    /// The Space a link with no matching route opens in, with `remembered`,
    /// the Space the preferences remember for the link's site, if any. The
    /// selected Space, or the first that can open, stands in for one that
    /// cannot.
    public Guid Space(LinkPreferences preferences, Guid? remembered, LinkRoutingContext context) {
        ArgumentNullException.ThrowIfNull(preferences);
        ArgumentNullException.ThrowIfNull(context);
        return space(preferences, remembered, context);
    }

    #endregion
}

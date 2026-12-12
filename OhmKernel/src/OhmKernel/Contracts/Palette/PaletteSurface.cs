namespace OhmKernel.Contracts;

/// The behavior and host services of a palette surface.
public sealed class PaletteSurface {
    #region Static Variables

    /// A window overlay that opens a new tab or fills a shown Start Page.
    public static readonly PaletteSurface NewTab = new(name: "newTab", startsNewTab: true, offersCommands: true,
        offersRestingCommands: true, offersSettings: true, offersAlternateOpenings: true, followsWindow: true, requiresStartPage: false,
        opensNatively: false, usesRememberedTabAsStandIn: false);

    /// A window overlay that edits the location of its source.
    public static readonly PaletteSurface Location = new(name: "location", startsNewTab: false, offersCommands: true,
        offersRestingCommands: true, offersSettings: true, offersAlternateOpenings: true, followsWindow: true, requiresStartPage: false,
        opensNatively: false, usesRememberedTabAsStandIn: false);

    /// The field in a particular Start Page card.
    public static readonly PaletteSurface Embedded = new(name: "embedded", startsNewTab: false, offersCommands: true,
        offersRestingCommands: false, offersSettings: true, offersAlternateOpenings: false, followsWindow: false, requiresStartPage: true,
        opensNatively: false, usesRememberedTabAsStandIn: false);

    /// A Quick Window field whose address opens in the same native destination.
    public static readonly PaletteSurface Detached = new(name: "detached", startsNewTab: false, offersCommands: false,
        offersRestingCommands: false, offersSettings: false, offersAlternateOpenings: false, followsWindow: false, requiresStartPage: false,
        opensNatively: true, usesRememberedTabAsStandIn: false);

    /// A compact overlay whose opener uses the source tab for all address picks.
    public static readonly PaletteSurface Compact = new(name: "compact", startsNewTab: false, offersCommands: true,
        offersRestingCommands: true, offersSettings: true, offersAlternateOpenings: false, followsWindow: true, requiresStartPage: false,
        opensNatively: false, usesRememberedTabAsStandIn: false);

    /// The passive Start Page that previews a Space during a swipe.
    public static readonly PaletteSurface Preview = new(name: "preview", startsNewTab: false, offersCommands: true,
        offersRestingCommands: false, offersSettings: true, offersAlternateOpenings: false, followsWindow: false, requiresStartPage: false,
        opensNatively: false, usesRememberedTabAsStandIn: true);

    /// The surfaces in wire order.
    public static IReadOnlyList<PaletteSurface> All { get; } = [NewTab, Location, Embedded, Detached, Compact, Preview];

    #endregion

    #region Variables

    /// The surface's stable name.
    public string Name { get; }

    /// The default opening uses the new-tab path.
    public bool StartsNewTab { get; }

    /// The host can run window commands.
    public bool OffersCommands { get; }

    /// The surface shows commands before the person types.
    public bool OffersRestingCommands { get; }

    /// The host can open Settings destinations.
    public bool OffersSettings { get; }

    /// Navigation rows offer alternate modifier choices.
    public bool OffersAlternateOpenings { get; }

    /// The source follows the window's shown content.
    internal bool FollowsWindow { get; }

    /// The source must be the Start Page of the card it appears on.
    internal bool RequiresStartPage { get; }

    /// The host navigates a native destination in place.
    internal bool OpensNatively { get; }

    /// The source is the window's remembered tab for a read-only Start Page preview.
    internal bool UsesRememberedTabAsStandIn { get; }

    #endregion

    #region Constructors

    /// Creates one surface with its navigation and host facts.
    private PaletteSurface(string name, bool startsNewTab, bool offersCommands, bool offersRestingCommands, bool offersSettings,
        bool offersAlternateOpenings, bool followsWindow, bool requiresStartPage, bool opensNatively, bool usesRememberedTabAsStandIn) {
        Name = name;
        StartsNewTab = startsNewTab;
        OffersCommands = offersCommands;
        OffersRestingCommands = offersRestingCommands;
        OffersSettings = offersSettings;
        OffersAlternateOpenings = offersAlternateOpenings;
        FollowsWindow = followsWindow;
        RequiresStartPage = requiresStartPage;
        OpensNatively = opensNatively;
        UsesRememberedTabAsStandIn = usesRememberedTabAsStandIn;
    }

    #endregion

    #region Actions - Lookup

    /// Finds the surface by its stable name.
    public static PaletteSurface? Named(string? name) => All.FirstOrDefault(surface => surface.Name == name);

    #endregion
}

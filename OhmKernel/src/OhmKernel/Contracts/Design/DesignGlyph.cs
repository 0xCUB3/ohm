namespace OhmKernel.Contracts;

/// Baseline symbol measures for desktop chrome. Individual controls can
/// choose a role or scale it with the surface they live on.
public sealed class DesignGlyph {
    #region Static Variables

    public static readonly DesignGlyph Toolbar = new("toolbar", 15, 400);
    public static readonly DesignGlyph Row = new("row", 13, 400);
    public static readonly DesignGlyph Menu = new("menu", 14, 400);
    public static readonly DesignGlyph Badge = new("badge", 10, 600);
    public static readonly DesignGlyph CompactControl = new("compactControl", 13, 600);

    public static readonly DesignGlyph MenuAccessory = new("menuAccessory", 12, 600);
    public static readonly DesignGlyph RowClose = new("rowClose", 12, 400);
    public static readonly DesignGlyph TabStatusMark = new("tabStatusMark", 7, 800);

    /// The search glyph in the palette field.
    public static readonly DesignGlyph PaletteSearch = new(name: "paletteSearch", size: 19, weight: 500);

    /// A symbol beside a palette result.
    public static readonly DesignGlyph PaletteResult = new(name: "paletteResult", size: 16, weight: 500);

    /// The glyph showing how the palette result will open.
    public static readonly DesignGlyph PaletteIntent = new(name: "paletteIntent", size: 18, weight: 500);

    /// A site's icon in the palette.
    public static readonly DesignGlyph PaletteFavicon = new(name: "paletteFavicon", size: 20, weight: 400);

    /// The security glyph beside the address.
    public static readonly DesignGlyph AddressSecurity = new(name: "addressSecurity", size: 12, weight: 500);

    /// Favicon shown when a recent tab has no picture.
    public static readonly DesignGlyph RecentTabPlaceholder = new(name: "recentTabPlaceholder", size: 40, weight: 400);

    /// Favicon beside the title of a recent tab.
    public static readonly DesignGlyph RecentTabFavicon = new(name: "recentTabFavicon", size: 16, weight: 400);

    /// Space identity shown over a recent tab's picture.
    public static readonly DesignGlyph RecentTabSpace = new(name: "recentTabSpace", size: 20, weight: 400);

    /// Status symbol at the head of a page failure.
    public static readonly DesignGlyph FailureStatus = new(name: "failureStatus", size: 34.56, weight: 600);

    /// The document mark on the tile that flies toward Downloads.
    public static readonly DesignGlyph DownloadFlight = new(name: "downloadFlight", size: 28, weight: 500);

    public static IReadOnlyList<DesignGlyph> All { get; } = [
        Toolbar, Row, Menu, Badge, CompactControl, MenuAccessory, RowClose, TabStatusMark,
        PaletteSearch, PaletteResult, PaletteIntent, PaletteFavicon, AddressSecurity,
        RecentTabPlaceholder, RecentTabFavicon, RecentTabSpace, FailureStatus, DownloadFlight
    ];

    #endregion

    #region Variables

    public string Name { get; }
    public double Size { get; }
    public int Weight { get; }

    #endregion

    #region Constructors

    private DesignGlyph(string name, double size, int weight) {
        Name = name;
        Size = size;
        Weight = weight;
    }

    #endregion
}

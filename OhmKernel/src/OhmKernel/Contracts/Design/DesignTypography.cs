namespace OhmKernel.Contracts;

/// Text roles from OhmTypography. The desktop uses these baseline metrics
/// when the platform does not supply the Mac's text styles. `All` is append-only.
public sealed class DesignTypography {
    #region Static Variables

    /// The display face's heavy weight axis value.
    public const int DisplayWeight = 800;

    /// Title of a single page or pane inside a Ohm-authored flow.
    public static readonly DesignTypography DisplayPage = new("displayPage", 24, DisplayWeight, 29);

    /// Heading that opens a group of rows inside a pane.
    public static readonly DesignTypography DisplaySection = new("displaySection", 17, DisplayWeight, 21);

    public static readonly DesignTypography Body = new("body", 13, 400, 16);
    public static readonly DesignTypography SupportingBody = new("supportingBody", 14, 400, 18);
    public static readonly DesignTypography ControlTitle = new("controlTitle", 13, 500, 16);
    public static readonly DesignTypography Label = new("label", 13, 600, 16);
    public static readonly DesignTypography Note = new("note", 12, 400, 15);
    public static readonly DesignTypography Lead = new("lead", 20, 500, 25);
    public static readonly DesignTypography Metadata = new("metadata", 10, 400, 13);
    public static readonly DesignTypography CompactMetadata = new("compactMetadata", 10, 400, 12);
    public static readonly DesignTypography Badge = new("badge", 10, 600, 12, tabular: true);
    public static readonly DesignTypography ButtonTitle = new("buttonTitle", 13, 700, 16);
    public static readonly DesignTypography CompactButtonTitle = new("compactButtonTitle", 11, 700, 14);
    public static readonly DesignTypography LargeButtonTitle = new("largeButtonTitle", 15, DisplayWeight, 19);
    public static readonly DesignTypography CapsLabel = new("capsLabel", 12, DisplayWeight, 15, tracking: 1.7);
    public static readonly DesignTypography SectionHeading = new("sectionHeading", 13, DisplayWeight, 16);
    public static readonly DesignTypography StartPageTitle = new("startPageTitle", 30, DisplayWeight, 36);
    public static readonly DesignTypography SettingsPageTitle = new("settingsPageTitle", 20, DisplayWeight, 24);

    /// The headline on the Setup welcome sheet.
    public static readonly DesignTypography SetupWelcome = new(
        name: "setupWelcome", size: 84, weight: DisplayWeight, lineHeight: 84, tracking: -1);

    /// Rounded display heading of a navigation or renderer failure.
    public static readonly DesignTypography DisplayFailure = new(
        name: "displayFailure", size: 34, weight: DisplayWeight, lineHeight: 39);

    /// Every shared typography role, in wire tag order.
    public static IReadOnlyList<DesignTypography> All { get; } = [
        DisplayPage, DisplaySection, Body, SupportingBody, ControlTitle, Label, Note, Lead, Metadata, CompactMetadata,
        Badge, ButtonTitle, CompactButtonTitle, LargeButtonTitle, CapsLabel, SectionHeading, StartPageTitle,
        SettingsPageTitle, SetupWelcome, DisplayFailure
    ];

    #endregion

    #region Variables

    /// The token's stable name.
    public string Name { get; }

    /// The role's base size, in points (CSS pixels on the desktop interface).
    public double Size { get; }

    /// The role's weight axis value.
    public int Weight { get; }

    /// The desktop line box in points, based on the native role's font metrics.
    public double LineHeight { get; }

    /// Additional letter spacing in points.
    public double Tracking { get; }

    /// Whether digits keep the same advance when their value changes.
    public bool Tabular { get; }

    #endregion

    #region Constructors

    private DesignTypography(string name, double size, int weight, double lineHeight, double tracking = 0,
        bool tabular = false) {
        Name = name;
        Size = size;
        Weight = weight;
        LineHeight = lineHeight;
        Tracking = tracking;
        Tabular = tabular;
    }

    #endregion

    #region Actions - Lookup

    /// The typography role named `name`, or null if none matches.
    public static DesignTypography? Named(string? name) => All.FirstOrDefault(role => role.Name == name);

    #endregion
}

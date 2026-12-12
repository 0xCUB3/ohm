namespace OhmKernel.Contracts;

/// Shared opacity roles for custom interaction, surface and accessibility
/// states. `All` is append-only.
public sealed class DesignOpacity {
    #region Static Variables

    /// Hairline separator opacity on brand surfaces.
    public static readonly DesignOpacity BrandHairline = new(name: "brandHairline", alpha: 0.18);

    /// Insertion line drawn while dragging items in a list or grid.
    public static readonly DesignOpacity DropIndicator = new(name: "dropIndicator", alpha: 0.72);

    /// Pointer hover wash over an interactive row or control.
    public static readonly DesignOpacity Hover = new(name: "hover", alpha: 0.08);

    /// The wash of ink under a selected row or control.
    public static readonly DesignOpacity Selection = new(name: "selection", alpha: 0.13);

    /// The edge a selected row or control wears.
    public static readonly DesignOpacity SelectionBorder = new(name: "selectionBorder", alpha: 0.1);

    /// The subtle shadow beneath a selected interactive control.
    public static readonly DesignOpacity SelectionShadow = new(name: "selectionShadow", alpha: 0.08);

    /// Translucent fill for resting chrome controls.
    public static readonly DesignOpacity ChromeSurface = new(name: "chromeSurface", alpha: 0.055);

    /// Subtle hairline border around controls and cards.
    public static readonly DesignOpacity Border = new(name: "border", alpha: 0.12);

    /// How far a selected tab on dark material lifts toward white.
    public static readonly DesignOpacity DarkSelectionLift = new(name: "darkSelectionLift", alpha: 0.1);

    /// The edge a selected tab wears over a dark sidebar.
    public static readonly DesignOpacity DarkSelectionBorder = new(name: "darkSelectionBorder", alpha: 0.18);

    /// A disabled glyph, as named by the original desktop contract.
    public static readonly DesignOpacity Disabled = new(name: "disabled", alpha: 0.5);

    /// Chrome belonging to an unfocused part of the window that stays usable.
    public static readonly DesignOpacity UnfocusedChrome = new(name: "unfocusedChrome", alpha: 0.5);

    /// Shadow opacity cast by a control or paper selection surface.
    public static readonly DesignOpacity ControlShadow = new(name: "controlShadow", alpha: 0.16);

    /// A status color washed under a row or tag, beneath its own text.
    public static readonly DesignOpacity StatusFill = new(name: "statusFill", alpha: 0.18);

    public static readonly DesignOpacity DisabledControl = new(name: "disabledControl", alpha: 0.42);
    public static readonly DesignOpacity SelectedTabPaper = new(name: "selectedTabPaper", alpha: 0.8);
    public static readonly DesignOpacity SelectedPinTint = new(name: "selectedPinTint", alpha: 0.3);

    /// Dims the browsing canvas behind a modal desktop sheet.
    public static readonly DesignOpacity SheetScrim = new(name: "sheetScrim", alpha: 0.55);

    /// The faint fill of the slot where a dragged sidebar item would land.
    public static readonly DesignOpacity DropSlot = new(name: "dropSlot", alpha: 0.035);

    /// The icon and title of a tab whose page is unloaded.
    public static readonly DesignOpacity UnloadedTab = new(name: "unloadedTab", alpha: 0.5);

    /// A folder or group's own tint across its sidebar surface.
    public static readonly DesignOpacity FolderWash = new(name: "folderWash", alpha: 0.12);

    /// An edge drawn in a folder or group's own tint.
    public static readonly DesignOpacity FolderBorder = new(name: "folderBorder", alpha: 0.5);

    /// A status drawn behind a sidebar row's content.
    public static readonly DesignOpacity StatusSurface = new(name: "statusSurface", alpha: 0.35);

    /// A status drawn across a pinned tile's own surface.
    public static readonly DesignOpacity ProminentStatusSurface = new(name: "prominentStatusSurface", alpha: 0.6);

    /// The loading fill behind the address.
    public static readonly DesignOpacity AddressLoading = new(name: "addressLoading", alpha: 0.55);

    /// Peak tint of the initial page shimmer on a dark canvas.
    public const double PageLoadingShimmerDark = 0.065;

    /// Peak tint of the initial page shimmer on a light canvas.
    public const double PageLoadingShimmerLight = 0.68;

    /// Share of the Space accent mixed into paper for the light shimmer.
    public const double PageLoadingShimmerLightTint = 0.03;

    /// The fill for the selected palette result.
    public static readonly DesignOpacity PaletteAccent = new(name: "paletteAccent", alpha: 0.22);

    /// The outline for the selected palette result.
    public static readonly DesignOpacity PaletteAccentBorder = new(name: "paletteAccentBorder", alpha: 0.45);

    /// The neutral fill behind a palette result.
    public static readonly DesignOpacity PaletteRow = new(name: "paletteRow", alpha: 0.045);

    /// The inline completion's opacity between highlight sweeps.
    public static readonly DesignOpacity CompletionRest = new(name: "completionRest", alpha: 0.65);

    /// The inline completion's opacity at the highlight's peak.
    public static readonly DesignOpacity CompletionPeak = new(name: "completionPeak", alpha: 0.95);

    /// The wash behind the status symbol on a page failure.
    public static readonly DesignOpacity FailurePlate = new(name: "failurePlate", alpha: 0.12);

    /// The quiet button's fill at rest.
    public static readonly DesignOpacity QuietButtonRest = new(name: "quietButtonRest", alpha: 0.07);

    /// The quiet button's fill under the pointer.
    public static readonly DesignOpacity QuietButtonHover = new(name: "quietButtonHover", alpha: 0.11);

    /// The quiet button's fill while pressed.
    public static readonly DesignOpacity QuietButtonPress = new(name: "quietButtonPress", alpha: 0.16);

    /// The prominent button's fill at rest.
    public static readonly DesignOpacity ProminentButtonRest = new(name: "prominentButtonRest", alpha: 0.92);

    /// The prominent button's fill while pressed.
    public static readonly DesignOpacity ProminentButtonPress = new(name: "prominentButtonPress", alpha: 0.78);

    /// The dimming behind a committed Peek with a pointer.
    public static readonly DesignOpacity PeekScrim = new(name: "peekScrim", alpha: 0.34);

    /// The dimming behind a committed Peek when transparency is reduced.
    public static readonly DesignOpacity OpaquePeekScrim = new(name: "opaquePeekScrim", alpha: 0.56);

    /// The white stroke over a pointer Peek's page edge.
    public static readonly DesignOpacity PeekBorder = new(name: "peekBorder", alpha: 0.16);

    /// Every opacity token, in wire tag order.
    public static IReadOnlyList<DesignOpacity> All { get; } = [
        BrandHairline, DropIndicator, Hover, Selection, SelectionBorder, SelectionShadow, ChromeSurface, Border,
        DarkSelectionLift, DarkSelectionBorder, Disabled, UnfocusedChrome, ControlShadow, StatusFill,
        DisabledControl, SelectedTabPaper, SelectedPinTint, SheetScrim, DropSlot, UnloadedTab, FolderWash, FolderBorder,
        StatusSurface, ProminentStatusSurface, AddressLoading, PaletteAccent, PaletteAccentBorder, PaletteRow,
        CompletionRest, CompletionPeak, FailurePlate, QuietButtonRest, QuietButtonHover, QuietButtonPress,
        ProminentButtonRest, ProminentButtonPress, PeekScrim, OpaquePeekScrim, PeekBorder
    ];

    #endregion

    #region Variables

    /// The token's stable name.
    public string Name { get; }

    /// The opacity factor, from 0 through 1.
    public double Alpha { get; }

    #endregion

    #region Constructors

    private DesignOpacity(string name, double alpha) {
        Name = name;
        Alpha = alpha;
    }

    #endregion

    #region Actions - Lookup

    /// The opacity token named `name`, or null if none matches.
    public static DesignOpacity? Named(string? name) => All.FirstOrDefault(opacity => opacity.Name == name);

    #endregion
}

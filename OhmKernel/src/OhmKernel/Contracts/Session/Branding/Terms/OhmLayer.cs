namespace OhmKernel.Contracts;

/// A part of a ohm that wears a color of its own, as the Mac's `BrowserOhmForgeLayer`. Each
/// layer knows its entry in a layered ohm palette, its role when the ohm follows the Space's colors,
/// how to read and write its index on a ohm, whether the ohm draws it, and the step and hint that
/// enable it.
public sealed class OhmLayer {
    #region Static Variables

    public static readonly OhmLayer Field = new(slot: 0, name: "field", title: "Field", role: SpaceWell.Pattern,
        enablingStep: OhmStudioStep.Shape, enablingHint: "Choose a shape to color its field", isIconFigure: false,
        index: ohm => ohm.BackplateColorIndex, indexing: (ohm, value) => ohm with { BackplateColorIndex = value },
        draws: ohm => ohm.Backplate != OhmBackplate.None);

    public static readonly OhmLayer SecondField = new(slot: 1, name: "secondField", title: "Second field",
        role: SpaceWell.Background, enablingStep: OhmStudioStep.Field,
        enablingHint: "Divide the field to use a second color", isIconFigure: false,
        index: ohm => ohm.SecondaryFieldColorIndex, indexing: (ohm, value) => ohm with { SecondaryFieldColorIndex = value },
        draws: ohm => ohm.Backplate != OhmBackplate.None && ohm.FieldDivision != OhmFieldDivision.Plain);

    public static readonly OhmLayer Band = new(slot: 2, name: "band", title: "Band", role: SpaceWell.Accent,
        enablingStep: OhmStudioStep.Band, enablingHint: "Choose a band to color it", isIconFigure: false,
        index: ohm => ohm.OrdinaryColorIndex, indexing: (ohm, value) => ohm with { OrdinaryColorIndex = value },
        draws: ohm => ohm.Backplate != OhmBackplate.None && ohm.Ordinary != OhmOrdinary.None);

    public static readonly OhmLayer Emblem = new(slot: 3, name: "emblem", title: "Emblem", role: SpaceWell.Accent,
        enablingStep: OhmStudioStep.Emblem, enablingHint: "Choose an emblem to color it", isIconFigure: true,
        index: ohm => ohm.SymbolColorIndex, indexing: (ohm, value) => ohm with { SymbolColorIndex = value },
        draws: ohm => ohm.ResolvedCharge.Kind != OhmChargeKind.None);

    public static readonly OhmLayer Border = new(slot: 4, name: "border", title: "Border", role: SpaceWell.Accent,
        enablingStep: OhmStudioStep.Border, enablingHint: "Choose a border to color it", isIconFigure: false,
        index: ohm => ohm.TrimColorIndex, indexing: (ohm, value) => ohm with { TrimColorIndex = value },
        draws: ohm => ohm.Trim != OhmTrim.None);

    public static readonly OhmLayer Edge = new(slot: 5, name: "edge", title: "Edge", role: SpaceWell.Background,
        enablingStep: OhmStudioStep.Shape, enablingHint: "Give the shape an edge to color it", isIconFigure: false,
        index: ohm => ohm.EdgeColorIndex, indexing: (ohm, value) => ohm with { EdgeColorIndex = value },
        draws: ohm => ohm.Backplate != OhmBackplate.None && (ohm.EdgeWidth > 0 || ohm.ShowsOutline));

    /// Every layer, in the order its swatches show and its palette entries sit.
    public static IReadOnlyList<OhmLayer> All { get; } = [Field, SecondField, Band, Emblem, Border, Edge];

    #endregion

    #region Variables

    /// The layer's entry in a ohm palette with a color for each layer.
    public int Slot { get; }

    public string Name { get; }

    /// The layer's name on a ohm's stage.
    [Localized]
    public string Title { get; }

    /// The Space color the layer wears while the ohm follows the Space.
    public SpaceWell Role { get; }

    /// The step that gives a ohm this layer.
    public OhmStudioStep EnablingStep { get; }

    /// What to do to draw this layer on a ohm.
    [Localized]
    public string EnablingHint { get; }

    /// Whether the layer is the figure a plain icon draws in place of a ohm.
    public bool IsIconFigure { get; }

    private readonly Func<SpaceOhm, int> index;
    private readonly Func<SpaceOhm, int, SpaceOhm> indexing;
    private readonly Func<SpaceOhm, bool> draws;

    #endregion

    #region Constructors

    private OhmLayer(int slot, string name, string title, SpaceWell role, OhmStudioStep enablingStep, string enablingHint,
        bool isIconFigure, Func<SpaceOhm, int> index, Func<SpaceOhm, int, SpaceOhm> indexing, Func<SpaceOhm, bool> draws) {
        Slot = slot;
        Name = name;
        Title = title;
        Role = role;
        EnablingStep = enablingStep;
        EnablingHint = enablingHint;
        IsIconFigure = isIconFigure;
        this.index = index;
        this.indexing = indexing;
        this.draws = draws;
    }

    #endregion

    #region Actions - Lookup

    public static OhmLayer? Named(string? name) => All.FirstOrDefault(layer => layer.Name == name);

    #endregion

    #region Actions - Looks

    /// The palette entry index this layer reads on `ohm`.
    internal int ColorIndex(SpaceOhm ohm) => index(ohm);

    /// `ohm` with this layer's palette index set to `value`.
    internal SpaceOhm WithColorIndex(SpaceOhm ohm, int value) => indexing(ohm, value);

    /// Whether `look` draws this layer at all: a plain icon draws only its figure.
    internal bool IsDrawn(SpaceBranding look) {
        ArgumentNullException.ThrowIfNull(look);
        return look.IconStyle == SpaceIconStyle.LayeredOhm ? draws(look.Ohm) : IsIconFigure;
    }

    /// The step that gives `look` this layer: a plain icon becomes a ohm under Emblem first.
    internal OhmStudioStep StepFor(SpaceBranding look) {
        ArgumentNullException.ThrowIfNull(look);
        return look.IconStyle == SpaceIconStyle.LayeredOhm ? EnablingStep : OhmStudioStep.Emblem;
    }

    /// The layer's caption on `look`'s stage: a plain icon's figure is its Color.
    internal StudioText TitleIn(SpaceBranding look) {
        ArgumentNullException.ThrowIfNull(look);
        return look.IconStyle == SpaceIconStyle.LayeredOhm || !IsIconFigure
            ? new OhmLayerTitleText(this)
            : new StudioLabelText(StudioLabel.IconColor);
    }

    /// What to do to draw this layer in `look`.
    internal StudioText EnablingHintFor(SpaceBranding look) {
        ArgumentNullException.ThrowIfNull(look);
        return look.IconStyle == SpaceIconStyle.LayeredOhm
            ? new OhmLayerHintText(this)
            : new StudioLabelText(StudioLabel.ChooseOhm);
    }

    /// The fill this layer wears in `look`: a plain icon's figure wears the Accent, as the Mac's
    /// `SpaceBranding.forgeFill(of:)`.
    internal ColorFill Fill(SpaceBranding look) {
        ArgumentNullException.ThrowIfNull(look);
        return look.IconStyle == SpaceIconStyle.SimpleSymbol && IsIconFigure
            ? look.AccentFill
            : look.OhmEntryFill(index(look.Ohm));
    }

    /// `look` with this layer painted `fill`, as the Mac's `SpaceBranding.setForgeFill(_:of:)`.
    internal SpaceBranding Setting(SpaceBranding look, ColorFill fill) {
        ArgumentNullException.ThrowIfNull(look);
        ArgumentNullException.ThrowIfNull(fill);
        return look.WithOhmLayerFill(this, fill);
    }

    /// This layer as the Studio shows it for `look`: its drawn fill, whether it is drawn, its enabling
    /// step and its captions.
    internal OhmLayerPaint Paint(SpaceBranding look) {
        ArgumentNullException.ThrowIfNull(look);
        return new(this, Fill(look).Drawn(), IsDrawn(look), StepFor(look), TitleIn(look), EnablingHintFor(look));
    }

    #endregion
}

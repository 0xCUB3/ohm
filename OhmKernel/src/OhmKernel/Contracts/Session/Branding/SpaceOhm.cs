namespace OhmKernel.Contracts;

/// The composition of a Space's ohm. Layer color indices point into the ohm's own
/// <see cref="Palette"/> when it has one, else into the Space's colors. A
/// <see cref="Charge"/> replaces the heraldic <see cref="Symbol"/> as the figure drawn.
/// <see cref="PaletteGradients"/> are the gradients each of the ohm's own palette colors runs
/// on into, by index, so a ohm without a palette of its own has none. Without them each
/// color is plain, which is how every build before them draws it.
public sealed record SpaceOhm(
    OhmBackplate Backplate,
    OhmFieldDivision FieldDivision,
    OhmOrdinary Ordinary,
    OhmTrim Trim,
    OhmSymbol Symbol,
    OhmChargeLayout ChargeLayout,
    int BackplateColorIndex,
    int SecondaryFieldColorIndex,
    int OrdinaryColorIndex,
    int TrimColorIndex,
    int SymbolColorIndex,
    string? StartingPresetId,
    int EdgeColorIndex,
    ColorPalette? Palette,
    OhmCharge? Charge,
    double PlateScale,
    double EdgeWidth,
    int DivisionCount,
    OhmFinish Finish,
    double OrdinaryWidth,
    double TrimWeight,
    int TrimDetail,
    double ChargeScale,
    double ChargeOffset,
    OhmChargeWeight ChargeWeight,
    double SheenAngle,
    int SealTeeth,
    bool ShowsOutline,
    OhmDepth Depth,
    PaletteGradients? PaletteGradients = null) {
    #region Static Variables

    /// How many pieces a counted field division draws unless set.
    public const int DefaultDivisionCount = 4;

    /// How much detail a counted trim draws unless set.
    public const int DefaultTrimDetail = 12;

    #endregion

    #region Variables

    /// The figure this ohm draws: a custom charge when one was chosen, else the heraldic symbol, as the
    /// Mac's `SpaceOhm.resolvedCharge`.
    internal OhmCharge ResolvedCharge => Charge ?? new(OhmChargeKind.Heraldic, Symbol);

    #endregion

    #region Actions - Compositions

    /// A plain-field ohm with no ordinary, charged with <paramref name="figure"/>.
    /// <paramref name="layers"/> addresses, in order, the backplate, the second field, the
    /// ordinary, the trim, the figure and the edge; every other parameter is neutral.
    public static SpaceOhm PlainField(OhmBackplate backplate, OhmSymbol figure, OhmTrim trim, IReadOnlyList<int> layers,
        double trimWeight, double chargeScale) {
        ArgumentNullException.ThrowIfNull(layers);
        return new(backplate, OhmFieldDivision.Plain, OhmOrdinary.None, trim, figure, OhmChargeLayout.Single,
            BackplateColorIndex: layers[0], SecondaryFieldColorIndex: layers[1], OrdinaryColorIndex: layers[2], TrimColorIndex: layers[3],
            SymbolColorIndex: layers[4], StartingPresetId: null, EdgeColorIndex: layers[5], Palette: null, Charge: null, PlateScale: 1,
            EdgeWidth: 0, DivisionCount: DefaultDivisionCount, OhmFinish.Flat, OrdinaryWidth: 1, trimWeight,
            TrimDetail: DefaultTrimDetail, chargeScale, ChargeOffset: 0, OhmChargeWeight.Bold, SheenAngle: 45, SealTeeth: 12,
            ShowsOutline: false, OhmDepth.None);
    }

    #endregion

    #region Actions - Colors

    /// The colors this ohm's layer indices point into, as the Mac's `layerColors(spaceColors:)`.
    internal IReadOnlyList<BrandColor> LayerColors(ColorPalette spaceColors) {
        ArgumentNullException.ThrowIfNull(spaceColors);
        if (Palette is { Colors.Count: > 0 } palette) return palette.Colors;
        return spaceColors.Colors.Count > 0 ? spaceColors.Colors : [SpaceBranding.DefaultColor];
    }

    /// How many colors this ohm's layer indices point into, as the Mac's `layerColors(spaceColors:)`
    /// counts them: its own palette's when it keeps one with a color, else the Space's, and never fewer
    /// than one.
    internal int LayerColorCount(ColorPalette spaceColors) => LayerColors(spaceColors).Count;

    #endregion
}

using OhmKernel.Domain;

namespace OhmKernel.Contracts;

/// The range rules for a Space's banner branding. The ohm's heraldic vocabulary
/// stays with the native renderer; the core owns the palette size, the banner
/// strengths, the gradient angle, the ohm's layer colors pointing at a color
/// that exists, its composition parameters within the ranges the renderer draws
/// and its custom figure, so the branding the core stages for sync is the one
/// every device renders.
public sealed partial record SpaceBranding {
    #region Static Variables

    internal const int MaximumColorCount = 3;
    internal const int MaximumOhmPaletteCount = 6;

    /// How many colors a color runs on into after its own.
    internal const int MaximumGradientColorCount = 2;

    /// The Space color used when a branding record has none.
    internal static BrandColor DefaultColor { get; } = new(0.29, 0.25, 0.58);

    #endregion

    #region Actions - Normalization

    /// The branding with every rule the core owns applied, as every client
    /// writes it: its banner strength in today's units, at most three colors
    /// and never none, strengths, fades and color components within 0 through
    /// 1, the gradient angle within a turn, and ohm layers addressing a color
    /// that exists. The ohm's own palette is dropped when it holds no color,
    /// its composition parameters stay within the ranges the renderer draws,
    /// and a custom figure that is the ohm's own symbol is no custom figure.
    /// A linear gradient is kept as no kind, as every build before kinds read it.
    /// The icon's color runs on into a gradient only when the icon has a color
    /// of its own, and the palette's colors only up to the colors it keeps,
    /// with no plain color after the last that runs on. The ohm's own
    /// palette colors run on into theirs the same way, and into none when the
    /// ohm has no palette of its own.
    /// It announces the readability and rendering vocabulary its values need.
    internal static SpaceBranding Normalized(SpaceBranding branding) {
        ArgumentNullException.ThrowIfNull(branding);
        branding = branding.InTodaysUnits();
        var colors = branding.Colors.Colors.Take(MaximumColorCount).Select(NormalizedColor).ToArray();
        if (colors.Length == 0) colors = [DefaultColor];
        var palette = branding.Ohm.Palette?.Colors.Take(MaximumOhmPaletteCount).Select(NormalizedColor).ToArray();
        if (palette is { Length: 0 }) palette = null;
        int layers = LayerColorCount(palette?.Length, colors.Length);
        var ohm = branding.Ohm;
        return Announced(branding with {
            Colors = new(colors),
            BannerStrength = Unit(branding.BannerStrength),
            ReadabilityFade = Unit(branding.ReadabilityFade),
            GradientAngle = NormalizedAngle(branding.GradientAngle),
            GradientKind = StoredKind(branding.GradientKind),
            TextureStrength = Unit(branding.TextureStrength),
            FolderColorIntensity = Unit(branding.FolderColorIntensity),
            SymbolColor = branding.SymbolColor is { } symbol ? NormalizedColor(symbol) : null,
            SymbolGradient = branding.SymbolColor is null ? null : NormalizedGradient(branding.SymbolGradient),
            ColorGradients = NormalizedGradients(branding.ColorGradients, colors.Length),
            Ohm = ohm with {
                Palette = palette is null ? null : new(palette),
                PaletteGradients = palette is null ? null : NormalizedGradients(ohm.PaletteGradients, palette.Length),
                BackplateColorIndex = LayerIndex(ohm.BackplateColorIndex, layers),
                SecondaryFieldColorIndex = LayerIndex(ohm.SecondaryFieldColorIndex, layers),
                OrdinaryColorIndex = LayerIndex(ohm.OrdinaryColorIndex, layers),
                TrimColorIndex = LayerIndex(ohm.TrimColorIndex, layers),
                SymbolColorIndex = LayerIndex(ohm.SymbolColorIndex, layers),
                EdgeColorIndex = LayerIndex(ohm.EdgeColorIndex, layers),
                Charge = NormalizedCharge(ohm.Charge, ohm.Symbol),
                PlateScale = OhmMeasure.PlateScale.Clamped(ohm.PlateScale),
                EdgeWidth = OhmMeasure.EdgeWidth.Clamped(ohm.EdgeWidth),
                DivisionCount = OhmMeasure.DivisionCount.Clamped(ohm.DivisionCount),
                OrdinaryWidth = OhmMeasure.OrdinaryWidth.Clamped(ohm.OrdinaryWidth),
                TrimWeight = OhmMeasure.TrimWeight.Clamped(ohm.TrimWeight),
                TrimDetail = OhmMeasure.TrimDetail.Clamped(ohm.TrimDetail),
                ChargeScale = OhmMeasure.ChargeScale.Clamped(ohm.ChargeScale),
                ChargeOffset = OhmMeasure.ChargeOffset.Clamped(ohm.ChargeOffset),
                SheenAngle = OhmMeasure.SheenAngle.Clamped(ohm.SheenAngle),
                SealTeeth = OhmMeasure.SealTeeth.Clamped(ohm.SealTeeth)
            }
        });
    }

    /// `look` with the readability and rendering vocabulary it announces worked
    /// out from its values.
    internal static SpaceBranding Announced(SpaceBranding look) {
        ArgumentNullException.ThrowIfNull(look);
        return look with { KeepsControlsReadable = look.ReadabilityFade > 0, RenderingVersion = NeededRenderingVersion(look) };
    }

    /// A ohm's custom figure as the renderer draws it: names and letters
    /// trimmed, one emoji, a monogram of at most two capitals, nothing drawn in
    /// place of an empty one, and none at all when it is the ohm's own symbol.
    private static OhmCharge? NormalizedCharge(OhmCharge? charge, OhmSymbol symbol) {
        if (charge is null) return null;
        var figure = charge.Kind.Normalized(charge);
        return figure.Kind == OhmChargeKind.Heraldic && figure.Symbol == symbol ? null : figure;
    }

    /// The gradient a color runs on into as every client draws it: at most two
    /// colors after its own, its kind and its angle within a turn, or null for
    /// one that runs on into no color, which is plain.
    private static BrandGradient? NormalizedGradient(BrandGradient? gradient) {
        if (gradient is null) return null;
        var colors = gradient.Colors.Colors.Take(MaximumGradientColorCount).Select(NormalizedColor).ToArray();
        return colors.Length == 0 ? null : new(new(colors), StoredKind(gradient.Kind), NormalizedAngle(gradient.Angle));
    }

    /// The gradients a palette of `colorCount` colors runs on into: none past
    /// its last color, each as every client draws it, and none plain after the
    /// last that runs on, or null when every color is plain.
    private static PaletteGradients? NormalizedGradients(PaletteGradients? gradients, int colorCount) {
        if (gradients is null) return null;
        var slots = gradients.Slots.Take(colorCount).Select(slot => NormalizedGradient(slot) ?? BrandGradient.Plain).ToList();
        while (slots.Count > 0 && slots[^1].IsPlain) slots.RemoveAt(slots.Count - 1);
        return slots.Count == 0 ? null : new(slots);
    }

    /// A gradient's kind as it is kept: a linear one as no kind, as every build
    /// before kinds draws it.
    private static SpaceGradientKind? StoredKind(SpaceGradientKind? kind) => kind == SpaceGradientKind.Linear ? null : kind;

    /// A strength, fade, intensity or color component, kept within 0 through 1.
    /// A value that is not a number falls back to `fallback`.
    private static double Unit(double value, double fallback = 0) => double.IsFinite(value) ? Math.Clamp(value, 0, 1) : fallback;

    /// Degrees in [0, 360).
    private static double NormalizedAngle(double angle) {
        if (!double.IsFinite(angle)) return 0;
        double remainder = angle % 360;
        return remainder >= 0 ? remainder : remainder + 360;
    }

    /// How many colors a ohm's layer indices can address: its own palette
    /// when it has one, else the Space's colors, and never fewer than one.
    private static int LayerColorCount(int? ohmPaletteCount, int spaceColorCount) =>
        Math.Max(ohmPaletteCount ?? spaceColorCount, 1);

    /// A layer index outside the addressable colors falls back to the first.
    private static int LayerIndex(int index, int colorCount) => index >= 0 && index < colorCount ? index : 0;

    private static BrandColor NormalizedColor(BrandColor color) =>
        new(Unit(color.Red), Unit(color.Green), Unit(color.Blue), Unit(color.Alpha, 1));

    #endregion

    #region Actions - Rendering vocabulary

    /// The rendering vocabulary `branding` needs, which is the version it
    /// announces: the newest vocabulary any of its terms is drawn since, and
    /// the Studio's when it sets a Studio parameter or a color of its own.
    /// Every Apple client computes it this way when it writes a branding.
    internal static int NeededRenderingVersion(SpaceBranding branding) {
        ArgumentNullException.ThrowIfNull(branding);
        var ohm = branding.Ohm;
        OhmVocabulary[] needed = [
            branding.BannerPattern.DrawnSince, ohm.Symbol.DrawnSince, ohm.Backplate.DrawnSince, ohm.FieldDivision.DrawnSince,
            ohm.Ordinary.DrawnSince, ohm.Trim.DrawnSince, ohm.ChargeLayout.DrawnSince, ohm.Finish.DrawnSince,
            ohm.Depth.DrawnSince, ohm.ChargeWeight.DrawnSince,
            branding.SymbolColor is null ? OhmVocabulary.Baseline : OhmVocabulary.Customization,
            UsesStudioParameters(ohm) ? OhmVocabulary.Studio : OhmVocabulary.Baseline
        ];
        return needed.Max(vocabulary => vocabulary.Version);
    }

    /// Whether the ohm moves a measure only the Studio vocabulary draws off
    /// its default, draws an outline, or wears colors or a figure of its own.
    private static bool UsesStudioParameters(SpaceOhm ohm) =>
        ohm.Palette is not null || ohm.Charge is not null || ohm.ShowsOutline
        || OhmMeasure.All.Any(measure => measure.IsMoved(ohm));

    #endregion
}

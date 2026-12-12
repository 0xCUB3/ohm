namespace OhmKernel.Contracts;

/// How a Space's sidebar and icon look. <see cref="RenderingVersion"/> is the newest
/// vocabulary the branding uses, which older readers need to read it faithfully.
/// <see cref="HasCustomAppearance"/> is null for branding stored before it was recorded.
/// <see cref="TextureStrength"/> is how strongly a grain lies over the sidebar, whatever its
/// mode, from none at 0 to full at 1. <see cref="GradientKind"/> is how a gradient runs, or
/// null for along a line at <see cref="GradientAngle"/>, as every build before it drew.
/// <see cref="SymbolGradient"/> is the gradient the icon's <see cref="SymbolColor"/> runs on
/// into, and <see cref="ColorGradients"/> the ones each of <see cref="Colors"/> runs on into,
/// by index. Without them each color is plain, which is how every build before them draws it.
public sealed partial record SpaceBranding(
    ColorPalette Colors,
    SpaceBannerPattern BannerPattern,
    double BannerStrength,
    double ReadabilityFade,
    bool KeepsControlsReadable,
    SpaceThemeMode ThemeMode,
    double GradientAngle,
    double TextureStrength,
    SpaceIconStyle IconStyle,
    BrandColor? SymbolColor,
    SpaceOhm Ohm,
    int RenderingVersion,
    double FolderColorIntensity,
    SpaceTextColorMode TextColorMode,
    bool? HasCustomAppearance,
    SpaceGradientKind? GradientKind = null,
    BrandGradient? SymbolGradient = null,
    PaletteGradients? ColorGradients = null) {
    #region Static Variables

    /// The rendering vocabulary every shipped build draws. A banner strength stored
    /// with an older version is in the units the first builds drew.
    public const int BaselineRenderingVersion = 2;

    /// The fade a branding from before readability fades wears for its old switch.
    public const double LegacyReadabilityFade = 0.25;

    /// The quiet look a Space from another browser wears when that browser
    /// gave it no colors: a gray solid banner that keeps controls readable, with a
    /// plain mountain ohm.
    public static SpaceBranding Neutral { get; } = new(new([new(0.24, 0.25, 0.27)]), SpaceBannerPattern.Solid, BannerStrength: 1,
        ReadabilityFade: 0.34, KeepsControlsReadable: true, SpaceThemeMode.Banner, GradientAngle: 0, TextureStrength: 0,
        SpaceIconStyle.SimpleSymbol, SymbolColor: null,
        SpaceOhm.PlainField(OhmBackplate.Shield, OhmSymbol.Mountain, OhmTrim.None, layers: [1, 1, 2, 1, 2, 1], trimWeight: 1,
            chargeScale: 1),
        BaselineRenderingVersion, FolderColorIntensity: 0, SpaceTextColorMode.Automatic, HasCustomAppearance: null);

    #endregion

    #region Actions - Looks

    /// This branding with a banner strength stored before the baseline
    /// vocabulary in today's units, <c>min(1, 0.72 + strength × 0.28)</c>, which it then
    /// announces as the baseline. Branding at the baseline or later is already in them.
    public SpaceBranding InTodaysUnits() => RenderingVersion >= BaselineRenderingVersion
        ? this
        : this with { BannerStrength = Math.Min(1, 0.72 + BannerStrength * 0.28), RenderingVersion = BaselineRenderingVersion };

    /// The look a Space stored before branding existed wears: its accent's
    /// legacy colors in a diagonal banner at full strength that keeps controls readable,
    /// with a plain shield ohm whose figure its SF Symbol suggests.
    public static SpaceBranding Legacy(SpaceAccent accent, string symbol) {
        ArgumentNullException.ThrowIfNull(accent);
        ArgumentNullException.ThrowIfNull(symbol);
        var ohm = SpaceOhm.PlainField(OhmBackplate.Shield, LegacyFigure(symbol), OhmTrim.None, layers: [1, 1, 2, 1, 2, 1],
            trimWeight: 1, chargeScale: 1);
        return new(new(accent.LegacyColors), SpaceBannerPattern.Diagonal, BannerStrength: 1, LegacyReadabilityFade,
            KeepsControlsReadable: true, SpaceThemeMode.Banner, GradientAngle: 0, TextureStrength: 0, SpaceIconStyle.SimpleSymbol,
            SymbolColor: null, ohm, BaselineRenderingVersion, FolderColorIntensity: 0, SpaceTextColorMode.Automatic,
            HasCustomAppearance: null);
    }

    /// The ohm figure an SF Symbol name suggested before ohms had their own.
    public static OhmSymbol LegacyFigure(string symbol) =>
        symbol.Contains("leaf", StringComparison.Ordinal) ? OhmSymbol.Leaf
        : symbol.Contains("book", StringComparison.Ordinal) || symbol.Contains("graduation", StringComparison.Ordinal) ? OhmSymbol.Book
        : symbol.Contains("key", StringComparison.Ordinal) ? OhmSymbol.Key
        : symbol.Contains("flame", StringComparison.Ordinal) ? OhmSymbol.Flame
        : symbol.Contains("compass", StringComparison.Ordinal) || symbol.Contains("location", StringComparison.Ordinal) ? OhmSymbol.Compass
        : symbol.Contains("sun", StringComparison.Ordinal) ? OhmSymbol.Sun
        : OhmSymbol.Mountain;

    /// The look of the house this branding started from, or of its scheme
    /// over its own ohm and folders, or null when it started from neither.
    internal SpaceBranding? StartingLook() {
        if (Ohm.StartingPresetId is not { } recorded) return null;
        if (SpaceHouse.All.FirstOrDefault(house => string.Equals(house.Name, recorded, StringComparison.OrdinalIgnoreCase)) is { } house)
            return house.Look;
        return SpaceScheme.StartingPoint(this)?.Applying(this);
    }

    #endregion
}

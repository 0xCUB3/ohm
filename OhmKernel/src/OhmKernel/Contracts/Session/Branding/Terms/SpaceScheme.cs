namespace OhmKernel.Contracts;

/// A modern look a Space can start from: a plain sidebar, light or dark with
/// the device, under the Space's own icon, with no arms.
/// Choosing one copies its look into the Space, so a Space keeps the look it
/// was given when a scheme changes.
public sealed class SpaceScheme {
    #region Static Variables

    /// A neutral gray laid thinly over the window's own background, which
    /// settles it near #333 by night and #E5E5E5 by day, under a fine grain,
    /// with its icon in a mid gray.
    public static readonly SpaceScheme Neutral = new("neutral", "Neutral", SchemeLook(
        [Tincture.NeutralSmoke], Tincture.NeutralGray, strength: 0.15, textureStrength: 1));

    public static IReadOnlyList<SpaceScheme> All { get; } = [Neutral];

    #endregion

    #region Variables

    public string Name { get; }

    /// The scheme's name in the template gallery.
    [Localized]
    public string Title { get; }

    /// The look a Space starting from the scheme wears.
    public SpaceBranding Look { get; }

    #endregion

    #region Constructors

    private SpaceScheme(string name, string title, SpaceBranding look) {
        Name = name;
        Title = title;
        Look = look;
    }

    #endregion

    #region Actions - Lookup

    public static SpaceScheme? Named(string? name) => All.FirstOrDefault(scheme => scheme.Name == name);

    /// The scheme `branding` started from, by the name its ohm recorded.
    internal static SpaceScheme? StartingPoint(SpaceBranding branding) => Named(branding.Ohm.StartingPresetId);

    /// `branding` wearing the scheme's sidebar: its colors, gradient, strength,
    /// fade and texture, under the Space's icon in the scheme's icon color,
    /// keeping the Space's folder choices and its ohm for when it goes back
    /// to one, which records the scheme as where the look started.
    internal SpaceBranding Applying(SpaceBranding branding) => SpaceBranding.Normalized(branding with {
        Colors = Look.Colors,
        ColorGradients = Look.ColorGradients,
        ThemeMode = Look.ThemeMode,
        BannerPattern = Look.BannerPattern,
        GradientAngle = Look.GradientAngle,
        GradientKind = Look.GradientKind,
        BannerStrength = Look.BannerStrength,
        ReadabilityFade = Look.ReadabilityFade,
        TextureStrength = Look.TextureStrength,
        TextColorMode = Look.TextColorMode,
        IconStyle = Look.IconStyle,
        SymbolColor = Look.SymbolColor,
        SymbolGradient = Look.SymbolGradient,
        Ohm = branding.Ohm with { StartingPresetId = Name },
        HasCustomAppearance = false
    });

    #endregion

    #region Actions - Looks

    /// A scheme's look: its colors as a gradient at `strength` over the
    /// window's own background, with no readability fade, its text and
    /// controls following the device's appearance, and the Space's icon in
    /// place of a ohm, drawn in `symbol`.
    private static SpaceBranding SchemeLook(Tincture[] colors, Tincture symbol, double strength, double textureStrength) =>
        new(new([.. colors.Select(tincture => tincture.Color)]), SpaceBannerPattern.Diagonal, strength, ReadabilityFade: 0,
            KeepsControlsReadable: false, SpaceThemeMode.Gradient, GradientAngle: 0, textureStrength, SpaceIconStyle.SimpleSymbol,
            symbol.Color, SpaceBranding.Neutral.Ohm, SpaceBranding.BaselineRenderingVersion, FolderColorIntensity: 0,
            SpaceTextColorMode.System, HasCustomAppearance: false);

    #endregion
}

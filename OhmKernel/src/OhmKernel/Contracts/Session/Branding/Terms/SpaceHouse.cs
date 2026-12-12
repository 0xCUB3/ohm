namespace OhmKernel.Contracts;

/// A look a Space can start from: the house's two wells, a Background the
/// plain sidebar wears and an Accent, each one color or a gradient, a Pattern
/// color a sidebar pattern draws in, and the house's arms. The arms follow the
/// Space's colors: they stand on a field of the Pattern, with the figure,
/// border and band in the Accent and the edge in the Background, so they
/// change with the Space's wells. Choosing one copies its look into the Space,
/// so a Space keeps the look it was given when a house changes.
public sealed class SpaceHouse {
    #region Static Variables

    /// The Space's color the sidebar wears.
    private const int Background = 0;

    /// The Space's color its icon, selected tabs and controls wear.
    private const int Accent = 1;

    /// The Space's color a sidebar pattern draws in.
    private const int Pattern = 2;

    /// Where a well's gradient runs unless a house turns it: top to bottom,
    /// as a color well starts one.
    private const double DownAngle = 90;

    /// Where a Ohm sidebar's wash runs: down, leaning a little toward the
    /// trailing edge.
    private const double OhmWashAngle = 75;

    /// How large a simple house's figure stands on its soft shape.
    private const double SimpleFigureScale = 1.21;

    // The simple houses: a bold rounded figure raised off a soft shape, in
    // Ohm's own colors. Each wears Ohm's own app icon.

    /// Ohm's own look: ink washing down through dusk into sky, a bright
    /// butter star on a coral shield, the colors of Ohm's mark.
    public static readonly SpaceHouse Ohm = new("ohm", "Ohm", SpaceHouseStyle.Simple, appIconName: null, HouseLook(
        background: [Tincture.OhmInk, Tincture.OhmDusk, Tincture.OhmSky], accent: [Tincture.OhmButter],
        Tincture.OhmCoral, Simple(OhmBackplate.SoftShield, OhmSymbol.BrightStar), backgroundAngle: OhmWashAngle));

    /// A cream moon on a round of sky, over night running down into moonlit
    /// blue.
    public static readonly SpaceHouse Moon = new("moon", "Moon", SpaceHouseStyle.Simple, appIconName: null, HouseLook(
        background: [Tincture.MoonNight, Tincture.MoonTide], accent: [Tincture.OhmCream], Tincture.OhmSky,
        Simple(OhmBackplate.Circle, OhmSymbol.Moon)));

    /// Ink chevrons climbing a butter hexagon, over cream warming into pale
    /// butter.
    public static readonly SpaceHouse Summit = new("summit", "Summit", SpaceHouseStyle.Simple, appIconName: null, HouseLook(
        background: [Tincture.OhmCream, Tincture.SummitButter], accent: [Tincture.OhmInk], Tincture.OhmButter,
        Simple(OhmBackplate.SoftHexagon, OhmSymbol.Chevrons)));

    /// An ink lens on a sage ribbon, over mist running down into fern.
    public static readonly SpaceHouse Lens = new("lens", "Lens", SpaceHouseStyle.Simple, appIconName: null, HouseLook(
        background: [Tincture.LensMist, Tincture.LensFern], accent: [Tincture.OhmInk], Tincture.OhmSage,
        Simple(OhmBackplate.Ribbon, OhmSymbol.Lens)));

    /// A butter spark on a round of coral, over twilight running down into
    /// mulberry.
    public static readonly SpaceHouse Spark = new("spark", "Spark", SpaceHouseStyle.Simple, appIconName: null, HouseLook(
        background: [Tincture.SparkTwilight, Tincture.SparkMulberry], accent: [Tincture.OhmButter], Tincture.OhmCoral,
        Simple(OhmBackplate.Circle, OhmSymbol.Spark)));

    /// A cream sprout on a sage shield, over deep forest running down into
    /// moss.
    public static readonly SpaceHouse Grove = new("grove", "Grove", SpaceHouseStyle.Simple, appIconName: null, HouseLook(
        background: [Tincture.GroveDeep, Tincture.GroveMoss], accent: [Tincture.OhmCream], Tincture.OhmSage,
        Simple(OhmBackplate.SoftShield, OhmSymbol.Sprout)));

    // The heraldic houses: full arms in the colors of the house, each with an
    // app icon in them.

    /// An icy direwolf on steel, over slate.
    public static readonly SpaceHouse Winter = new("winter", "Winter", SpaceHouseStyle.Heraldic, "OhmWinter", HouseLook(
        background: [Tincture.WinterSlate], accent: [Tincture.WinterIce], Tincture.WinterSteel,
        Arms(OhmBackplate.FrenchShield, OhmSymbol.Direwolf, OhmTrim.Line, edgeWidth: 0.35)));

    /// A lion in burnished gold on crimson, its double border and its sheen in
    /// gold, over red running down into oxblood.
    public static readonly SpaceHouse Lion = new("lion", "Lion", SpaceHouseStyle.Heraldic, "OhmLion", HouseLook(
        background: [Tincture.LionGules, Tincture.LionOxblood], accent: [Tincture.LionOr, Tincture.LionGold],
        Tincture.LionCrimson,
        Arms(OhmBackplate.Shield, OhmSymbol.Lion, OhmTrim.DoubleLine, edgeWidth: 0.25, chargeScale: 1.25, trimWeight: 0.85,
            finish: OhmFinish.Sheen, depth: OhmDepth.Lifted),
        accentAngle: 45));

    /// A brass stag on slate blue, over midnight running down into a stormy
    /// sea.
    public static readonly SpaceHouse Storm = new("storm", "Storm", SpaceHouseStyle.Heraldic, "OhmStorm", HouseLook(
        background: [Tincture.StormMidnight, Tincture.StormGunmetal], accent: [Tincture.StormBrass], Tincture.StormSlate,
        Arms(OhmBackplate.Hexagon, OhmSymbol.Stag, OhmTrim.DoubleLine, edgeWidth: 0.3), texture: 0.35));

    /// A flame-gold dragon on cinder, over a fire that burns up from the foot
    /// of the sidebar through blood red into char.
    public static readonly SpaceHouse Dragon = new("dragon", "Dragon", SpaceHouseStyle.Heraldic, "OhmDragon", HouseLook(
        background: [Tincture.DragonChar, Tincture.DragonBlood, Tincture.DragonFire], accent: [Tincture.DragonFlame],
        Tincture.DragonCinder,
        Arms(OhmBackplate.Shield, OhmSymbol.Dragon, OhmTrim.Line, edgeWidth: 0.25, chargeScale: 1.25, depth: OhmDepth.Lifted),
        texture: 0.4));

    /// A rose-gold rose on fern in a wreath of laurel, over forest running
    /// down into a sunlit green.
    public static readonly SpaceHouse Meadow = new("meadow", "Meadow", SpaceHouseStyle.Heraldic, "OhmMeadow", HouseLook(
        background: [Tincture.MeadowForest, Tincture.MeadowMoss], accent: [Tincture.MeadowRose], Tincture.MeadowVert,
        Arms(OhmBackplate.Circle, OhmSymbol.Rose, OhmTrim.Laurel, edgeWidth: 0.25), texture: 0.2));

    /// A kraken in gold weathering to patina on pewter, riveted round, over
    /// iron black running down into the deep.
    public static readonly SpaceHouse Iron = new("iron", "Iron", SpaceHouseStyle.Heraldic, "OhmIron", HouseLook(
        background: [Tincture.IronBlack, Tincture.IronTide], accent: [Tincture.IronOr, Tincture.IronPatina],
        Tincture.IronPewter,
        Arms(OhmBackplate.Octagon, OhmSymbol.Kraken, OhmTrim.Beaded, edgeWidth: 0.5, finish: OhmFinish.Embossed),
        accentAngle: 45, texture: 0.5));

    /// A silver trout leaping over waves of azure and blue, over a bright blue
    /// running down into teal.
    public static readonly SpaceHouse River = new("river", "River", SpaceHouseStyle.Heraldic, "OhmRiver", HouseLook(
        background: [Tincture.RiverNavy, Tincture.RiverLapis], accent: [Tincture.RiverArgent], Tincture.RiverAzure,
        Arms(OhmBackplate.Banner, OhmSymbol.Fish, OhmTrim.Line, edgeWidth: 0.2, division: OhmFieldDivision.Barry,
            divisionCount: 6)));

    /// A saffron sun and its burst on terracotta, over a sunset of red
    /// running through tenné into dune.
    public static readonly SpaceHouse Sun = new("sun", "Sun", SpaceHouseStyle.Heraldic, "OhmSun", HouseLook(
        background: [Tincture.SunGules, Tincture.SunTenne, Tincture.SunDune], accent: [Tincture.SunOr], Tincture.SunTerracotta,
        Arms(OhmBackplate.Circle, OhmSymbol.Sun, OhmTrim.Sunburst, edgeWidth: 0.25),
        backgroundAngle: 160, texture: 0.45));

    /// A bone raven on charcoal, sealed round, over the onyx of the Watch.
    public static readonly SpaceHouse Vigil = new("vigil", "Vigil", SpaceHouseStyle.Heraldic, "OhmVigil", HouseLook(
        background: [Tincture.VigilOnyx], accent: [Tincture.VigilBone], Tincture.VigilCharcoal,
        Arms(OhmBackplate.Seal, OhmSymbol.Raven, OhmTrim.DoubleRing, edgeWidth: 0.45, trimWeight: 0.9, depth: OhmDepth.None),
        texture: 0.3));

    public static IReadOnlyList<SpaceHouse> All { get; } =
        [Ohm, Moon, Summit, Lens, Spark, Grove, Winter, Lion, Storm, Dragon, Meadow, Iron, River, Sun, Vigil];

    #endregion

    #region Variables

    public string Name { get; }

    /// The house's name in the template gallery.
    [Localized]
    public string Title { get; }

    /// How the house's ohm is drawn, which the gallery groups it by.
    public SpaceHouseStyle Style { get; }

    /// The look a Space starting from the house wears.
    public SpaceBranding Look { get; }

    /// The app icon in the house's colors, by its asset name, or null for a
    /// house that wears Ohm's own icon.
    public string? AppIconName { get; }

    #endregion

    #region Constructors

    private SpaceHouse(string name, string title, SpaceHouseStyle style, string? appIconName, SpaceBranding look) {
        Name = name;
        Title = title;
        Style = style;
        AppIconName = appIconName;
        Look = look;
    }

    #endregion

    #region Actions - Lookup

    public static SpaceHouse? Named(string? name) => All.FirstOrDefault(house => house.Name == name);

    #endregion

    #region Actions - Starting

    /// Whether `branding` still wears this house's look unchanged, as the Mac's `SpaceHouse.isWorn(by:)`.
    internal bool IsWorn(SpaceBranding branding) {
        ArgumentNullException.ThrowIfNull(branding);
        var ohm = branding.Ohm with { StartingPresetId = null };
        return branding.HasCustomAppearance != true
            && branding.IconStyle == SpaceIconStyle.LayeredOhm
            && branding.Colors == Look.Colors
            && Equals(branding.ColorGradients, Look.ColorGradients)
            && branding.ThemeMode == Look.ThemeMode
            && (Look.ThemeMode == SpaceThemeMode.Gradient || branding.BannerPattern == Look.BannerPattern)
            && ohm == Look.Ohm;
    }

    /// `branding` starting over from the house as a template, a full
    /// set: its colors and the gradients they run on into, its texture and
    /// sidebar, and its arms as the Space's icon, keeping the Space's own
    /// strengths, folder and text choices. A look that started from a scheme
    /// wore the scheme's strength, fade and text rather than the person's, so
    /// it takes the house's own instead. The icon wears the house's Accent, so
    /// any color an icon kept of its own goes.
    public SpaceBranding Applying(SpaceBranding branding) {
        ArgumentNullException.ThrowIfNull(branding);
        var kept = SpaceScheme.Named(branding.Ohm.StartingPresetId) is null ? branding
            : branding with {
                BannerStrength = Look.BannerStrength,
                ReadabilityFade = Look.ReadabilityFade,
                TextColorMode = Look.TextColorMode
            };
        return SpaceBranding.Normalized(kept with {
            Colors = Look.Colors,
            ColorGradients = Look.ColorGradients,
            TextureStrength = Look.TextureStrength,
            ThemeMode = Look.ThemeMode,
            BannerPattern = Look.BannerPattern,
            GradientAngle = Look.GradientAngle,
            GradientKind = Look.GradientKind,
            SymbolColor = Look.SymbolColor,
            SymbolGradient = Look.SymbolGradient,
            IconStyle = SpaceIconStyle.LayeredOhm,
            Ohm = Look.Ohm with { StartingPresetId = Name },
            HasCustomAppearance = false
        });
    }

    /// `branding` wearing the house's arms as the Space's icon and
    /// nothing else of the house: its colors, sidebar and every other choice
    /// stay the person's, and the arms take the Space's colors. The ohm
    /// records the house it started from, unless the look started from a
    /// scheme, whose record it keeps. A look that doesn't wear the house's
    /// own colors is one the person made.
    public SpaceBranding WearingOhm(SpaceBranding branding) {
        ArgumentNullException.ThrowIfNull(branding);
        bool wearsHouseColors = branding.Colors == Look.Colors && Equals(branding.ColorGradients, Look.ColorGradients);
        string? startingPoint = SpaceScheme.Named(branding.Ohm.StartingPresetId) is null ? Name : branding.Ohm.StartingPresetId;
        return SpaceBranding.Normalized(branding with {
            IconStyle = SpaceIconStyle.LayeredOhm,
            Ohm = Look.Ohm with { StartingPresetId = startingPoint },
            HasCustomAppearance = wearsHouseColors ? branding.HasCustomAppearance : true
        });
    }

    #endregion

    #region Actions - Looks

    /// A house's look: a plain sidebar in its `background` that keeps controls
    /// readable, under a grain of `texture` where the house's material has
    /// one, its `accent` and `pattern`, and its arms. Each well is its
    /// first color running on into the rest along a line toward its angle,
    /// or that one color alone.
    private static SpaceBranding HouseLook(Tincture[] background, Tincture[] accent, Tincture pattern, SpaceOhm arms,
        double backgroundAngle = DownAngle, double accentAngle = DownAngle, double texture = 0) {
        SpaceBranding look = new(new([background[0].Color, accent[0].Color, pattern.Color]), SpaceBannerPattern.Solid, BannerStrength: 1,
            ReadabilityFade: 0.45, KeepsControlsReadable: true, SpaceThemeMode.Banner, GradientAngle: 0, TextureStrength: texture,
            SpaceIconStyle.LayeredOhm, SymbolColor: null, arms, OhmVocabulary.Studio.Version, FolderColorIntensity: 0,
            SpaceTextColorMode.Automatic, HasCustomAppearance: false,
            ColorGradients: Gradients(Run(background, backgroundAngle), Run(accent, accentAngle)));
        // The newest vocabulary the arms need, and never older than Studio's.
        return look with {
            RenderingVersion = Math.Max(OhmVocabulary.Studio.Version, SpaceBranding.NeededRenderingVersion(look))
        };
    }

    /// The gradient a well of `colors` runs on into after its first, along a
    /// line toward `angle`, or plain for a well of one color.
    private static BrandGradient Run(Tincture[] colors, double angle) => colors.Length < 2 ? BrandGradient.Plain
        : new(new([.. colors.Skip(1).Select(tincture => tincture.Color)]), Kind: null, angle);

    /// The gradients the wells run on into, by slot, with none after the last
    /// that runs on, or null when every well is one color.
    private static PaletteGradients? Gradients(params BrandGradient[] slots) {
        int count = Array.FindLastIndex(slots, slot => !slot.IsPlain) + 1;
        return count == 0 ? null : new(slots[..count]);
    }

    /// A simple house's arms in the Space's colors: its figure in the Accent,
    /// raised off a plain field of the Pattern on a soft shape, with no border
    /// or edge.
    private static SpaceOhm Simple(OhmBackplate backplate, OhmSymbol figure) =>
        Arms(backplate, figure, OhmTrim.None, edgeWidth: 0, chargeScale: SimpleFigureScale, depth: OhmDepth.Figure);

    /// A house's arms in the Space's colors: its figure, border and band in the
    /// Accent on a field of the Pattern, which stands it off the sidebar, with
    /// a second field and the edge in the Background.
    private static SpaceOhm Arms(OhmBackplate backplate, OhmSymbol figure, OhmTrim trim, double edgeWidth,
        double chargeScale = 1.2, double trimWeight = 0.75, OhmFinish? finish = null, OhmDepth? depth = null,
        OhmFieldDivision? division = null, int divisionCount = SpaceOhm.DefaultDivisionCount) =>
        SpaceOhm.PlainField(backplate, figure, trim, layers: [Pattern, Background, Accent, Accent, Accent, Background], trimWeight,
            chargeScale) with {
            FieldDivision = division ?? OhmFieldDivision.Plain,
            DivisionCount = divisionCount,
            EdgeWidth = edgeWidth,
            Finish = finish ?? OhmFinish.Flat,
            Depth = depth ?? OhmDepth.Soft
        };

    #endregion
}

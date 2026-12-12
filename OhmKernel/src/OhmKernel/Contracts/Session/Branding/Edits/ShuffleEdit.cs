namespace OhmKernel.Contracts;

/// Chooses a new ohm and colors afresh from the parts More Customization offers, seeded by
/// <see cref="Seed"/>, as the Mac's `BrowserOhmForge.shuffled(_:)`: a dark tincture for the Background,
/// a light one for the Accent, each sometimes running on into its harmony partner, and the ohm in the
/// Space's colors.
public sealed record ShuffleEdit(int Seed) : SpaceLookEdit {
    #region Static Variables

    private const double DarkLuminanceCeiling = 0.3;
    private const double LightLuminanceFloor = 0.42;
    private const double GradientAngleStep = 45;
    private const int GradientAngleSteps = 8;

    private static readonly IReadOnlyList<BrandColor> DarkTinctures =
        [.. Tincture.All.Select(tincture => tincture.Color).Where(color => color.EncodedLuminance < DarkLuminanceCeiling)];

    private static readonly IReadOnlyList<BrandColor> LightTinctures =
        [.. Tincture.All.Select(tincture => tincture.Color).Where(color => color.EncodedLuminance > LightLuminanceFloor)];

    private static readonly IReadOnlyList<OhmFieldDivision> OfferedDivisions =
        [.. OhmFieldDivision.Offered.Where(division => division != OhmFieldDivision.Plain)];

    private static readonly IReadOnlyList<OhmOrdinary> OfferedOrdinaries =
        [.. OhmOrdinary.Offered.Where(ordinary => ordinary != OhmOrdinary.None)];

    private static readonly IReadOnlyList<OhmSymbol> OfferedSymbols =
        [.. OhmSymbol.All.Where(symbol => symbol.IsOffered)];

    private static readonly IReadOnlyList<OhmChargeLayout> MultiLayouts =
        [OhmChargeLayout.Paired, OhmChargeLayout.Trio];

    #endregion

    #region Actions - Applying

    internal override SpaceBranding Edited(SpaceBranding look) {
        Random random = new(Seed);
        var dark = Pick(random, DarkTinctures);
        var light = Pick(random, LightTinctures);
        var ohm = look.Ohm with {
            Backplate = Pick(random, OhmBackplate.Offered),
            FieldDivision = Chance(random, 0.5) ? OhmFieldDivision.Plain : Pick(random, OfferedDivisions),
            Ordinary = Chance(random, 0.5) ? OhmOrdinary.None : Pick(random, OfferedOrdinaries),
            Symbol = Pick(random, OfferedSymbols),
            Charge = null,
            ChargeLayout = Chance(random, 0.75) ? OhmChargeLayout.Single : Pick(random, MultiLayouts),
            Trim = Pick(random, OhmTrim.Offered)
        };
        ohm = Pick(random, OhmFinishChoice.All).Applying(ohm);
        return (look with { IconStyle = SpaceIconStyle.LayeredOhm, Ohm = ohm })
            .FollowingSpaceColors()
            .WearingPattern(SpaceBannerPattern.Solid)
            .WithBackgroundFill(Run(random, dark))
            .WithAccentFill(Run(random, light)) with { HasCustomAppearance = true };
    }

    private static bool Chance(Random random, double odds) => random.NextDouble() < odds;

    private static T Pick<T>(Random random, IReadOnlyList<T> choices) => choices[random.Next(choices.Count)];

    private static ColorFill Run(Random random, BrandColor color) => Chance(random, 0.5)
        ? new([color, ColorHarmony.Run(color)[0]], SpaceGradientKind.Linear, random.Next(GradientAngleSteps) * GradientAngleStep)
        : ColorFill.Of(color);

    #endregion
}

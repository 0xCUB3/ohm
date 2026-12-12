using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Everything the appearance editor and Ohm Studio show for `Look`: which
/// house, palette, finish and sidebar pattern it wears, its starting look and
/// the figure its ohm draws, whether its ohm follows the Space's colors,
/// whether its sidebar draws a pattern, each ohm layer's swatch and
/// captions, and the parts each Ohm Studio gallery offers. It reads no
/// state, so a host may ask it without an app.
public sealed record LookChoices(SpaceBranding Look) : StandaloneQuery<LookChoicesAnswer> {
    #region Actions - Answering

    internal override LookChoicesAnswer Answer(StandaloneContext context) {
        var ohm = Look.Ohm;
        var starting = Look.StartingLook();
        return new(
            SpaceHouse.All.FirstOrDefault(house => house.IsWorn(Look)),
            SpacePalette.All.FirstOrDefault(palette => palette.IsWorn(Look)),
            OhmFinishChoice.All.FirstOrDefault(choice => choice.IsWorn(ohm)),
            starting,
            Look.OhmFollowsSpace,
            Look.ShowsPattern,
            [.. OhmLayer.All.Select(layer => layer.Paint(Look))],
            WornPattern: Look.WornPattern,
            Shapes: Kept(OhmBackplate.Offered, ohm.Backplate),
            Fields: Kept(OhmFieldDivision.Offered, ohm.FieldDivision),
            Bands: Kept(OhmOrdinary.Offered, ohm.Ordinary),
            Borders: Kept(OhmTrim.Offered, ohm.Trim),
            Arrangements: Kept(OhmChargeLayout.Offered, ohm.ChargeLayout),
            StartingCharge: starting?.Ohm.ResolvedCharge);
    }

    /// The parts a gallery `offered`, and then `worn` where it is none of them, since a ohm that already
    /// wears another keeps it, as the Mac's More Customization does.
    private static IReadOnlyList<TPart> Kept<TPart>(IReadOnlyList<TPart> offered, TPart worn) =>
        offered.Contains(worn) ? offered : [.. offered, worn];

    #endregion
}

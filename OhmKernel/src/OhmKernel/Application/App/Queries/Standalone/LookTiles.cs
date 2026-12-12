using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// What every house and palette tile draws, in picker order, computed once per
/// process from the core's fixed sets. It reads no state, so a host may ask it
/// without an app.
public sealed record LookTiles() : StandaloneQuery<LookTilesAnswer> {
    #region Static Variables

    private static readonly Lazy<LookTilesAnswer> Cached = new(Build);

    #endregion

    #region Actions - Answering

    internal override LookTilesAnswer Answer(StandaloneContext context) => Cached.Value;

    private static LookTilesAnswer Build() => new(
        [.. SpaceHouse.All.Select(house => new HouseTilePaint(house, house.Look.Paint()))],
        [.. SpacePalette.All.Select(palette => new PaletteTilePaint(palette, palette.BackgroundFill.Drawn(), palette.AccentFill.Drawn()))]);

    #endregion
}

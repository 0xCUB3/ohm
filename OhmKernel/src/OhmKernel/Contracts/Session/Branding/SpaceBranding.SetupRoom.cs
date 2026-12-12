namespace OhmKernel.Contracts;

/// A look as the room setup's window sits in draws it, as the Mac's
/// `BrowserSetupPaperRoom`: a sheet of paper in the look's Background colors, softened toward
/// parchment, or slate in the dark, so the window stands forward.
public sealed partial record SpaceBranding {
    #region Static Variables

    /// How far the look's colors soften toward the ground.
    private const double RoomSoftening = 0.35;

    /// The warm paper the room softens toward in the light, the Mac's `OhmBrandPalette.parchment`.
    private static BrandColor Parchment { get; } = new(246 / 255.0, 238 / 255.0, 219 / 255.0);

    /// The blue-gray the room softens toward in the dark, the Mac's `OhmBrandPalette.slate`.
    private static BrandColor Slate { get; } = new(43 / 255.0, 58 / 255.0, 92 / 255.0);

    #endregion

    #region Actions - Setup

    /// The room this look colors, over parchment and over slate.
    internal SetupRoomPaint SetupRoom() => new(OverParchment: Room(Parchment), OverSlate: Room(Slate));

    /// The Background's colors softened toward `ground`, running along a line toward the Background's
    /// direction, whatever its own kind, as the room draws them.
    private DrawnFill Room(BrandColor ground) =>
        (BackgroundFill.Softened(ground, RoomSoftening) with { Kind = SpaceGradientKind.Linear }).Drawn();

    #endregion
}

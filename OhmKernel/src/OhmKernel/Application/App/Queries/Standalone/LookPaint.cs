using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Everything a drawing of `Look` needs, for a look that is not a Space's,
/// such as a house's or a palette's tile or a preview, as a Space's paint
/// gives it for its own look. It reads no state, so a host may ask it without
/// an app.
public sealed record LookPaint(SpaceBranding Look) : StandaloneQuery<SpacePaint> {
    #region Actions - Answering

    internal override SpacePaint Answer(StandaloneContext context) => Look.Paint();

    #endregion
}

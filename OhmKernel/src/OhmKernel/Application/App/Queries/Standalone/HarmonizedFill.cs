using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// `Fill` with a color added where Ohm's harmony puts it, as a color well's
/// Add Color does. `OhmPlacedSecond` says whether Ohm placed the fill's
/// second color and the person has not moved it since, which the platform
/// knows from its own editing: then a third reruns Ohm's run from the
/// first color, and otherwise it carries on the person's two. A fill that
/// holds the most colors comes back as it is. It reads no state, so a host
/// may ask it without an app.
public sealed record HarmonizedFill(ColorFill Fill, bool OhmPlacedSecond) : StandaloneQuery<ColorFill> {
    #region Actions - Answering

    internal override ColorFill Answer(StandaloneContext context) => Fill.Harmonized(OhmPlacedSecond);

    #endregion
}

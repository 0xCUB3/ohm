using OhmKernel.Application;

namespace OhmKernel.Contracts;

#region Types

/// The factor a zoom step reaches, or null when there is no further step.
public sealed record PageZoomTarget(double? Factor);

#endregion

/// Looks up the next zoom for a page whose live factor is held by its host.
public sealed record DescribePageZoomStep(PageZoomStep Step, double Current, double DefaultZoom)
    : StandaloneQuery<PageZoomTarget> {
    #region Static Variables

    /// The levels offered by the Apple Settings control.
    public static IReadOnlyList<double> Levels => PageZoomStep.Levels;

    #endregion

    #region Actions - Answering

    internal override PageZoomTarget Answer(StandaloneContext context) => new(Step.Target(Current, DefaultZoom));

    #endregion
}

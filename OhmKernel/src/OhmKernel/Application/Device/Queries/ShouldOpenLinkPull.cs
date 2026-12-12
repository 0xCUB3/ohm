using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Whether a link pull was released far enough from its origin and was not
/// moving back toward the link. Distances are in logical window pixels and
/// velocities are in logical pixels per second.
public sealed record ShouldOpenLinkPull(double X, double Y, double VelocityX, double VelocityY) : Query<bool> {
    #region Static Variables

    private const double ActivationRadius = 28;
    private const double CancellationRadialVelocity = -12;

    #endregion

    #region Actions - Answering

    internal override bool Answer(OhmApp app) {
        var distance = Math.Sqrt(X * X + Y * Y);
        var radialVelocity = (X * VelocityX + Y * VelocityY) / distance;
        return double.IsFinite(distance) && distance >= ActivationRadius && double.IsFinite(radialVelocity)
            && radialVelocity >= CancellationRadialVelocity;
    }

    #endregion
}

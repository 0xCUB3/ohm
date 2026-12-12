using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Shows `Place`: where a button or chip leads, or a page the person opened.
/// A place the walk does not hold now, such as a step it no longer takes or a
/// Space the manual setup no longer holds, shows the place it gives way to.
/// Refused with `SetupBusy` while setup applies an import.
public sealed record ShowSetupPlace(SetupPlace Place) : SetupFlowIntent {
    #region Actions - Device

    /// Moves the open setup to `Place`, or to the place it gives way to in the
    /// current walk, recording whether the move went back toward the welcome.
    internal override void Apply(Device device, DeviceTurn turn) => device.ReviseFlow(turn.Changes, (flow, _) => {
        if (flow.Phase.HoldsWalk) throw new Rejected(new SetupBusy());
        var walk = device.Walking(flow);
        var next = Place.Entering(walk);
        return flow with { Place = next, CameBack = next.ComesBackFrom(flow.Place, walk) };
    });

    #endregion
}

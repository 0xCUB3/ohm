using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The Spaces the browser `Source` brings in, under Bring Tabs, while setup
/// reviews them.
public sealed record SetupSourcePlace(ImportSource Source) : SetupPlace {
    #region Actions - Walking

    /// This place lies under Bring Tabs.
    internal override SetupWalkStep? Within() => SetupWalkStep.Bring;

    /// One level deep under Bring Tabs.
    internal override (int Step, int Depth) Position(SetupWalkContext walk) => (walk.PositionOf(SetupWalkStep.Bring), 1);

    /// Once setup no longer reviews the browser's Spaces, the place gives
    /// way to Bring Tabs, or to where that step gives way.
    internal override SetupPlace Following(SetupWalkContext walk) =>
        walk.Reviews(Source) ? this : new SetupStepPlace(SetupWalkStep.Bring).Entering(walk);

    /// Back up to Bring Tabs.
    internal override SetupOfferedButton? Leading(SetupWalkContext walk) =>
        walk.Offer(SetupButton.Back, walk.Showing(new SetupStepPlace(SetupWalkStep.Bring)));

    /// Done, returning up to Bring Tabs.
    internal override SetupOfferedButton Forward(SetupWalkContext walk) =>
        walk.Offer(SetupButton.Done, walk.Showing(new SetupStepPlace(SetupWalkStep.Bring)));

    /// This page edits no draft Space.
    internal override Guid? EditedSpace(SetupWalkContext walk) => null;

    #endregion
}

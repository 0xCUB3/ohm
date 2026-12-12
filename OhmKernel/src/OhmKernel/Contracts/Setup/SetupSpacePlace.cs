using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The page of the manual setup's Space `SpaceId`, under Spaces.
public sealed record SetupSpacePlace(Guid SpaceId) : SetupPlace {
    #region Actions - Walking

    /// This place lies under Spaces.
    internal override SetupWalkStep? Within() => SetupWalkStep.Spaces;

    /// One level deep under Spaces.
    internal override (int Step, int Depth) Position(SetupWalkContext walk) => (walk.PositionOf(SetupWalkStep.Spaces), 1);

    /// A Space the manual setup no longer holds gives way to Spaces.
    internal override SetupPlace Following(SetupWalkContext walk) =>
        walk.Holds(SpaceId) ? this : new SetupStepPlace(SetupWalkStep.Spaces);

    /// Back up to Spaces.
    internal override SetupOfferedButton? Leading(SetupWalkContext walk) =>
        walk.Offer(SetupButton.Back, walk.Showing(new SetupStepPlace(SetupWalkStep.Spaces)));

    /// Done, returning up to Spaces.
    internal override SetupOfferedButton Forward(SetupWalkContext walk) =>
        walk.Offer(SetupButton.Done, walk.Showing(new SetupStepPlace(SetupWalkStep.Spaces)));

    /// This page edits `SpaceId`.
    internal override Guid? EditedSpace(SetupWalkContext walk) => SpaceId;

    #endregion
}

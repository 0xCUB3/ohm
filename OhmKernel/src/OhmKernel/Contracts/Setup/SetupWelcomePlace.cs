using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The welcome, filling Setup before any step: the steps ahead, the line the
/// walk starts with, and the way in.
public sealed record SetupWelcomePlace() : SetupPlace {
    #region Actions - Walking

    /// The welcome stands before every step.
    internal override SetupWalkStep? Within() => null;

    /// The welcome precedes step index zero.
    internal override (int Step, int Depth) Position(SetupWalkContext walk) => (-1, 0);

    /// The welcome is always valid in any walk.
    internal override SetupPlace Following(SetupWalkContext walk) => this;

    /// Cancel when the entry and platform let the person leave from the welcome, or null.
    internal override SetupOfferedButton? Leading(SetupWalkContext walk) =>
        walk.IsLeavable ? walk.Offer(SetupButton.Cancel, new SetupLeaveMove()) : null;

    /// Continue into the walk's opening step.
    internal override SetupOfferedButton Forward(SetupWalkContext walk) =>
        walk.Offer(SetupButton.Continue, walk.Showing(new SetupStepPlace(walk.Opening)));

    /// The welcome edits no Space.
    internal override Guid? EditedSpace(SetupWalkContext walk) => null;

    #endregion
}

using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The review is imported, with `PasswordCount` of its passwords, and
/// `UnsavedPasswordCount` more that could not be saved, which the summary
/// adds to those the setup's earlier imports could not save. Setup reads the
/// next chosen browser if one remains.
public sealed record FinishImportCommit(int PasswordCount, int UnsavedPasswordCount) : SetupFlowIntent {
    #region Actions - Device

    /// Records the import summary and starts reading the next chosen browser,
    /// or leaves setup idle after the last one.
    internal override void Apply(Device device, DeviceTurn turn) => device.ReviseFlow(turn.Changes, (flow, _) => {
        if (flow.Phase != SetupPhase.Committing || flow.Review is not { } review) return flow;
        var summary = new SetupSummary(IsImport: true, review.IncludedTabCount, Math.Max(PasswordCount, 0),
            review.Spaces.Count(space => space.Included),
            Math.Max(UnsavedPasswordCount, 0) + (flow.Summary?.UnsavedPasswordCount ?? 0));
        var queue = flow.Queue is { } current ? current with { Index = current.Index + 1 } : null;
        var done = flow with {
            Phase = SetupPhase.Idle,
            Selected = [.. flow.Selected.Where(source => source != review.Source)],
            Queue = queue,
            Source = null,
            Review = null,
            Failure = null,
            Summary = summary
        };
        if (queue?.Current is { } next) return done with { Phase = SetupPhase.Reading, Source = next };
        return done;
    });

    #endregion
}

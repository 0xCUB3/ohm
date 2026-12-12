using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Starts reading the next chosen browser, which the platform reads and hands
/// back in `ReviewImport`, or leaves setup idle when no browser is chosen.
public sealed record ContinueImport() : SetupFlowIntent {
    #region Actions - Device

    /// Prepares the next read when a chosen browser is available.
    internal override void Apply(Device device, DeviceTurn turn) => device.ReviseFlow(turn.Changes, (chosen, _) => {
        var flow = Device.Idle(chosen);
        if (flow.Selected.Count == 0)
            return flow with { Phase = SetupPhase.Idle, Source = null, Failure = null };
        var queue = flow.Queue is { Current: not null } current && current.Sources.Skip(current.Index).ToHashSet().SetEquals(flow.Selected)
            ? current : new SetupImportQueue([.. flow.Offered.Where(flow.Selected.Contains)], 0);
        if (queue.Current is not { } source)
            return flow with {
                Queue = queue,
                Phase = SetupPhase.Idle,
                Failure = new(SetupFailureReason.SourceUnavailable, null, null)
            };
        return flow with { Queue = queue, Phase = SetupPhase.Reading, Source = source, Failure = null };
    });

    #endregion
}

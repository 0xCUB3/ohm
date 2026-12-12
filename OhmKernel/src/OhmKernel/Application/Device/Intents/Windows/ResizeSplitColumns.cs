using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Records the share of the width each column of a split group takes in one
/// window. Shares that drift from summing to one are normalized; a list that
/// cannot describe columns, or whose length does not match the live rendered
/// split, is refused with `InvalidSplitColumnShares`. When `ExpectedMembers` is
/// supplied, a gesture whose ordered columns changed under it is refused with
/// `SelectionChanged` without writing.
public sealed record ResizeSplitColumns(Guid WindowId, Guid GroupId, IReadOnlyList<double> Shares,
    IReadOnlyList<Guid>? ExpectedMembers = null) : WindowIntent {
    #region Actions - Device

    internal override void Apply(Device device, DeviceTurn turn) {
        var window = device.Opened(WindowId);
        var session = device.Workspace(window.WorkspaceId).Current;
        if (SplitColumnShares.Accepted(Shares) is null) throw new Rejected(new InvalidSplitColumnShares());
        var live = Window.RenderedMembers(session, GroupId);
        if (ExpectedMembers is { } expected && !live.SequenceEqual(expected)) throw new Rejected(new SelectionChanged());
        if (Shares.Count != live.Count) throw new Rejected(new InvalidSplitColumnShares());
        lock (device.Gate) Device.Publish(device.Changing([window], resized => {
            resized.Resize(GroupId, Shares);
            resized.Repair(session);
        }, session), turn.Changes);
    }

    #endregion
}

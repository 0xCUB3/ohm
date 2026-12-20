using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The disposable seed was replaced with the `CloudRecords` records the
/// cloud held.
public sealed record CloudSeedReplaced(long Attempt, int CloudRecords) : CloudSyncControlIntent {
    #region Actions - Sync

    /// The first launch took the cloud's content in place of its seed, so the
    /// transport starts over from it.
    internal override List<CloudSyncStep> Steps(CloudSyncControl control) {
        if (!control.Current(Attempt)) return control.Finish();
        control.ObservedCloud = CloudRecords;
        if (!control.Reset(overwritesCloud: false, Attempt)) return control.Finish();
        return control.AfterSeed(Attempt);
    }

    #endregion
}

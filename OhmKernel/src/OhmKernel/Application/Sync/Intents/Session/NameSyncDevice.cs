using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// What this device is called on the person's other ones, and the SF Symbol
/// that stands for it. The tabs open here carry it from their next change on.
public sealed record NameSyncDevice(string Name, string Symbol) : CloudSyncIntent {
    #region Actions - Sync

    internal override IncomingSyncRecords? Apply(NativeSessionAuthority workspace, CloudSyncTurn turn) {
        NativeSessionAuthority.Naming(turn.Sync, Name, Symbol);
        return null;
    }

    #endregion
}

using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The transport starts under `RecordSchema`, the newest record schema it
/// reads and writes. A cursor and server fields kept under an older schema
/// are left behind, so records the older build skipped are fetched again and
/// no upload builds on a server copy it could not read; everything else is
/// kept.
public sealed record OpenCloudTransport(int RecordSchema) : CloudTransportIntent {
    #region Actions - Sync

    /// Starts the transport under the schema it reads, initializing its state
    /// on first open. The caller holds the lock.
    private void Open(CloudTransportStore transport) {
        if (!transport.Adopted) {
            var state = CloudTransportRecord.Initial(RecordSchema);
            bool recovers = transport.Storage is { CloudRecoveryRequested: true };
            if (recovers) state = state.Recovering();
            if (transport.ResetsOnAdoption && !state.AwaitsAccountDecision)
                state = CloudTransportRecord.Initial(RecordSchema);
            transport.Save(state, CloudFieldWrite.Cleared, DeviceAdoption.CloudTransport);
            transport.Adopted = true;
            transport.ResetsOnAdoption = false;
            transport.Device.NoteAdopted(DeviceAdoption.CloudTransport);
            transport.NeedsRecovery = transport.Record.RequiresFullPull;
            if (recovers) transport.Storage!.ConsumeCloudRecovery();
            return;
        }
        if (transport.Record.RecordSchema < RecordSchema)
            transport.Save(transport.Record with { RecordSchema = RecordSchema, EngineState = null }, CloudFieldWrite.Cleared);
    }

    #endregion

    #region Actions - Routing

    internal override IReadOnlyList<Change> Apply(CloudTransportStore transport, Func<bool> journalHoldsUploads) =>
        transport.Changing(() => Open(transport));

    #endregion
}

using System.Collections.Immutable;

using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// What this device keeps to sync its settings, and which parts of sync it
/// keeps to itself.
internal sealed partial class Device {
    #region Variables

    private volatile SettingsLedger settingsLedger = SettingsLedger.Empty;
    private volatile ImmutableHashSet<SyncPart> syncPartsOff = [];
    /// How many times what the person chose for ad blocking changed.
    private long blockingRevision;

    internal SettingsLedger SettingsLedger => settingsLedger;

    internal ImmutableHashSet<SyncPart> SyncPartsOff => syncPartsOff;

    /// Whether the person's search catalog is kept, not only offered.
    internal bool KeepsSearchCatalog => searchCatalog is not null;

    /// What the person chose for filtering, without settling whether a device
    /// that never chose blocks, which the first page that asks does.
    internal FilterPreferences SyncedFilterChoices {
        get {
            lock (gate) return contentBlocking.Preferences(contentBlocking.BlocksContent ?? true, links.CleansCopiedLinks);
        }
    }

    /// What the settings that sync are read from, equal while none changed.
    internal object SettingsBasis {
        get {
            var preferences = PersistentPreferences();
            lock (gate) return (blockingRevision, links, shortcuts, searchCatalog, preferences, persistentWorkspace);
        }
    }

    #endregion

    #region Actions - Settings sync

    internal void KeepSettingsLedger(SettingsLedger ledger, bool saves) {
        lock (gate) {
            settingsLedger = ledger;
            if (saves) storage?.EnqueueDevice(Records());
        }
    }

    internal void KeepSyncPart(SyncPart part, bool syncs) {
        lock (gate) {
            syncPartsOff = syncs ? syncPartsOff.Remove(part) : syncPartsOff.Add(part);
            storage?.EnqueueDevice(Records());
        }
    }

    /// The settings of the persistent session's Space `spaceId`, or null for one it lacks.
    internal SpaceSettings? Settings(Guid spaceId) => Persistent() is (_, var session) ? session.Current.Space(spaceId)?.Settings : null;

    /// Pauses blocking on `origin` as another device did from `spaceId`, or
    /// blocks there again.
    internal void TakePausedSite(SiteOrigin origin, Guid spaceId, bool isPaused, ChangeFeed changes) {
        if (!origin.IsValid) return;
        lock (gate) {
            if (!contentBlocking.SetBlocking(spaceId, origin, !isPaused, keeps: true).Changed) return;
            blockingRevision++;
            storage?.EnqueueDevice(Records());
            changes.Publish(new SiteContentBlockingChanged(contentBlocking.BlockingSites));
        }
    }

    #endregion
}

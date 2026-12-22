using System.Collections.Immutable;

namespace OhmKernel.Application;

/// The extensions each profile the persistent session browses with has, which
/// the device store keeps so they are known before any engine runs. Never
/// synced: what an engine installed is this device's.
internal sealed partial class Device {
    #region Variables

    private ImmutableDictionary<Guid, ExtensionLibrary> extensions = ImmutableDictionary<Guid, ExtensionLibrary>.Empty;

    #endregion

    #region Actions - Extensions

    /// `profileId`'s extensions, or a list no engine has reported yet.
    internal ExtensionLibrary Extensions(Guid profileId) {
        lock (gate) return extensions.GetValueOrDefault(profileId, ExtensionLibrary.Unmet);
    }

    /// Keeps `library` as `profileId`'s extensions, saved when it changed.
    internal void KeepExtensions(Guid profileId, ExtensionLibrary library) {
        lock (gate) {
            if (ReferenceEquals(extensions.GetValueOrDefault(profileId, ExtensionLibrary.Unmet), library)) return;
            extensions = extensions.SetItem(profileId, library);
            storage?.EnqueueDevice(Records());
        }
    }

    /// Forgets the extensions of `profiles`, whose engines erased them.
    internal void ForgetExtensions(IReadOnlyList<Guid> profiles, bool enqueue = true) {
        lock (gate) {
            var kept = extensions.RemoveRange(profiles);
            if (kept.Count == extensions.Count) return;
            extensions = kept;
            if (enqueue) storage?.EnqueueDevice(Records());
        }
    }

    #endregion
}

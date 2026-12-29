using OhmKernel.Contracts;
using OhmKernel.Domain;

namespace OhmKernel.Application;

/// Builds the session a first launch starts with when no seed is supplied.
internal static class FirstSession {
    #region Actions - Creating

    /// The session a first launch starts with when nothing is carried to it:
    /// the first-install Space, marked as the disposable seed, with identities
    /// from `ids`, stamped at `now` as the session stores the time. See
    /// `FirstInstallSession`.
    public static SessionState FirstInstall(Func<Guid> ids, DateTimeOffset now) {
        ArgumentNullException.ThrowIfNull(ids);
        var stamped = StoredSessionCodec.Date(StoredSessionCodec.Seconds(now));
        var space = SpaceTemplate.FirstInstall.Make(ids(), ids(), ids, number: 1, stamped);
        return new([space], DefaultSpaceId: null, DisposableSeedMarker: ids(), SpaceDeletions: [], AppPreferences: null);
    }

    #endregion
}

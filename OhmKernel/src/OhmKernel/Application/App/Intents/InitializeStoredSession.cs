using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Gives a session file that holds no session its first one before returning:
/// `Seed`, or without one the session a first launch starts with
/// (`FirstInstallSession`). A core whose file already holds a session, or that
/// keeps nothing on disk, publishes nothing.
///
/// `Seed` is a session a platform builds, such as an isolated run's fixture:
/// its fields alone, with each Space's history inside it.
[MessageLimit(MessageLimitAttribute.SessionBytes)]
public sealed record InitializeStoredSession(SessionState? Seed) : Intent {
    #region Actions - App

    private void Initialize(OhmApp app, ChangeFeed changes) {
        if (app.Storage is not { } target || app.StoredSession is not null) return;
        // A file that holds a session this core could not take over is refused
        // at creation, so one found here was written by an initialization whose
        // takeover failed: it is as unreadable now as it was then.
        if (target.HoldsSession) throw new Rejected(new StorageUnreadable(StorageFailure.Damaged));
        var session = Seed ?? FirstSession.FirstInstall(app.Ids.Next, app.Clock.Now);
        try {
            target.Install(session, journal: null);
        } catch (StorageException error) {
            throw new Rejected(new SaveFailed(error.Reason));
        } catch (IOException) {
            throw new Rejected(new SaveFailed(StorageFailure.Unavailable));
        } catch (UnauthorizedAccessException) {
            throw new Rejected(new SaveFailed(StorageFailure.ReadOnly));
        }
        app.Establish(session, journal: null, legacySelection: null);
        changes.Publish(new SessionInitialized());
    }

    #endregion

    #region Actions - Routing

    internal override IReadOnlyList<Change> Route(OhmApp app) => app.Turn(changes => Initialize(app, changes));

    #endregion
}

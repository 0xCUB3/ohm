using OhmKernel.Application;

namespace OhmKernel.Contracts;

#region Types

public sealed record StandaloneQuickWindowDestination(Guid? SpaceId);

#endregion

/// The Space a blank Quick Window browses when there is no browser window
/// on screen. It uses the Space a browser window would open on, provided that
/// Space can be browsed without unlocking it.
public sealed record StandaloneQuickWindowSpace : Query<StandaloneQuickWindowDestination> {
    #region Actions - Answering

    internal override StandaloneQuickWindowDestination Answer(OhmApp app) {
        if (app.Device.Persistent() is not (_, var authority)) return new(null);
        Guid windowId;
        lock (app.Device.Gate) windowId = app.Device.WindowToOpen(app.Ids);
        var session = authority.Current;
        if (app.Device.OpeningSpace(windowId, session) is not { } spaceId) return new(null);
        var space = session.Spaces.FirstOrDefault(space => space.Id == spaceId);
        return new(space is not null && !authority.IsDeleting(space.Id) && !authority.IsLocked(space) ? space.Id : null);
    }

    #endregion
}

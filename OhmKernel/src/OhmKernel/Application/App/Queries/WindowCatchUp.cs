using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The workspace and window a desktop read model may have missed when an
/// intent's reply was lost. Reading them together preserves the order of
/// the sidebar tabs and the cards the window shows.
public sealed record WindowCatchUp(Guid WorkspaceId, Guid WindowId) : Query<CaughtUp> {
    #region Actions - Answering

    internal override CaughtUp Answer(OhmApp app) {
        var window = app.Device.Opened(WindowId);
        if (window.WorkspaceId != WorkspaceId) throw new Rejected(new WindowNotOpen(WindowId));
        var workspace = app.Device.Workspace(WorkspaceId);
        var session = workspace.Current;
        lock (app.Device.Gate) return new([
            new WorkspaceOpened(WorkspaceId, workspace.Kind, session),
            new WindowChanged(app.Device.PublishedWindows[WindowId]),
        ]);
    }

    #endregion
}

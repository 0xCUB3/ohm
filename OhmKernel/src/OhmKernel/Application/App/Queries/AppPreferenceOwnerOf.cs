using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The workspace that keeps the app preferences followed by `WorkspaceId`.
public sealed record AppPreferenceOwnerOf(Guid WorkspaceId) : Query<Guid> {
    #region Actions - Answering

    internal override Guid Answer(OhmApp app) => app.Device.AppPreferenceOwner(app.Device.Workspace(WorkspaceId));

    #endregion
}

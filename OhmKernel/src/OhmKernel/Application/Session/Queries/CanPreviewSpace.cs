using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Whether the sidebar may disclose the contents of this Space in a preview.
/// The same access gate covers the Space and the profile it shares.
[RefreshedBy(typeof(SpaceLockChanged), typeof(SpaceSettingsChanged), typeof(SpacesChanged), typeof(WorkspaceChanged),
    typeof(WorkspaceClosed))]
public sealed record CanPreviewSpace(Guid WorkspaceId, Guid SpaceId) : Query<bool> {
    #region Actions - Answering

    internal override bool Answer(OhmApp app) {
        var workspace = app.Device.Workspace(WorkspaceId);
        return Device.Available(workspace.Current, SpaceId) is { } space && !workspace.IsLocked(space);
    }

    #endregion
}

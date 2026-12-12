using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Chooses whether the command palette keeps its rows under a header for
/// their kind or blends them into one ranked list.
public sealed record ChoosePaletteLayout(Guid WorkspaceId, PaletteLayout Layout) : SessionIntent(WorkspaceId) {
    #region Actions - Session

    internal override SessionEdit? Edit(NativeSessionAuthority workspace, SessionTurn turn) {
        workspace.RequirePreferenceOwner();
        var preferences = workspace.Preferences(turn.Basis);
        return workspace.Preferred(turn.Basis, preferences with { Palette = preferences.Palette with { Layout = Layout } });
    }

    #endregion
}

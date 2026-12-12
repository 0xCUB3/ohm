using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Sets whether the command palette offers results of `Source`, leaving
/// every other kind as it is.
public sealed record SetPaletteSourceOffered(Guid WorkspaceId, PaletteSource Source, bool IsOffered) : SessionIntent(WorkspaceId) {
    #region Actions - Session

    internal override SessionEdit? Edit(NativeSessionAuthority workspace, SessionTurn turn) {
        workspace.RequirePreferenceOwner();
        var preferences = workspace.Preferences(turn.Basis);
        return workspace.Preferred(turn.Basis, preferences with { Palette = preferences.Palette.Offering(Source, IsOffered) });
    }

    #endregion
}

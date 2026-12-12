using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Moves the palette's section `Source` to stand at `Index` among the
/// sections a person arranges, held to their range.
public sealed record MovePaletteSection(Guid WorkspaceId, PaletteSource Source, int Index) : SessionIntent(WorkspaceId) {
    #region Actions - Session

    internal override SessionEdit? Edit(NativeSessionAuthority workspace, SessionTurn turn) {
        workspace.RequirePreferenceOwner();
        var preferences = workspace.Preferences(turn.Basis);
        return workspace.Preferred(turn.Basis, preferences with { Palette = preferences.Palette.MovingSection(Source, Index) });
    }

    #endregion
}

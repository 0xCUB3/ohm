using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Sets the most rows the palette shows of `Source`; a number outside one to
/// `PalettePreferences.MaximumLimit` goes back to the kind's own.
public sealed record LimitPaletteSource(Guid WorkspaceId, PaletteSource Source, int Limit) : SessionIntent(WorkspaceId) {
    #region Actions - Session

    internal override SessionEdit? Edit(NativeSessionAuthority workspace, SessionTurn turn) {
        workspace.RequirePreferenceOwner();
        var preferences = workspace.Preferences(turn.Basis);
        return workspace.Preferred(turn.Basis, preferences with { Palette = preferences.Palette.Limiting(Source, Limit).Restored() });
    }

    #endregion
}

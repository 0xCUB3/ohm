using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Puts the palette's sections back in their default order, each kept on or
/// off and showing as many rows as the person set.
public sealed record RestorePaletteSectionOrder(Guid WorkspaceId) : SessionIntent(WorkspaceId) {
    #region Actions - Session

    internal override SessionEdit? Edit(NativeSessionAuthority workspace, SessionTurn turn) {
        workspace.RequirePreferenceOwner();
        var preferences = workspace.Preferences(turn.Basis);
        return workspace.Preferred(turn.Basis, preferences with { Palette = preferences.Palette.RestoringSectionOrder() });
    }

    #endregion
}

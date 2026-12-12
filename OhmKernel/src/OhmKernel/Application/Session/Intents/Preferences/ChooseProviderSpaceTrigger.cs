using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Chooses when a space after a search provider's shortcut in the palette
/// searches that provider.
public sealed record ChooseProviderSpaceTrigger(Guid WorkspaceId, SearchProviderSpaceTrigger Trigger) : SessionIntent(WorkspaceId) {
    #region Actions - Session

    internal override SessionEdit? Edit(NativeSessionAuthority workspace, SessionTurn turn) {
        workspace.RequirePreferenceOwner();
        var preferences = workspace.Preferences(turn.Basis);
        return workspace.Preferred(turn.Basis, preferences with { Palette = preferences.Palette with { ProviderSpaceTrigger = Trigger } });
    }

    #endregion
}

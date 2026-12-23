using OhmKernel.Application;
using OhmKernel.Domain;

namespace OhmKernel.Contracts;

/// Sets what every agent chat in a Space is told, or clears it with blank
/// text, which reaches the person's other devices with the time they wrote it.
/// Only the person decides it: the Space must be unlocked, and an agent's
/// wording is sent once they allowed it. A private window's Space has none.
public sealed record SetSpaceInstructions(Guid WorkspaceId, Guid SpaceId, string Instructions) : SessionIntent(WorkspaceId) {
    #region Actions - Session

    internal override SessionEdit? Edit(NativeSessionAuthority workspace, SessionTurn turn) {
        workspace.RequireOwnedSpaces();
        if (workspace.Kind.IsPrivate) throw new Rejected(new PrivateSpaceHasNoInstructions(WorkspaceId));
        var space = workspace.Editable(turn.Basis, SpaceId);
        var written = Instructions.ReplaceLineEndings("\n").Trim();
        if (written.Length > SpaceSettings.MaximumInstructions) throw new Rejected(new InstructionsTooLong(SpaceSettings.MaximumInstructions));
        if (written == space.Settings.Instructions) return new(turn.Basis, SyncStaging.Edit);
        return workspace.SettingSpace(turn.Basis, space, settings => settings with {
            Instructions = written,
            InstructionsModifiedAt = SpaceSettings.Chosen(settings.InstructionsModifiedAt, turn.Now)
        }, SyncStaging.Edit);
    }

    #endregion
}

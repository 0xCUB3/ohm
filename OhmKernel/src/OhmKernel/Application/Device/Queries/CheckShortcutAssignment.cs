using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Checks what pressing `Keys` (formatted as `KeysTitle`) for `Command` does:
/// returns a commit to assign or confirm replacing conflicting commands, or a
/// localized validation warning when the keys cannot be bound.
public sealed record CheckShortcutAssignment(ShortcutCommand Command, KeyCombination Keys, string KeysTitle)
    : Query<ShortcutAssignment> {
    #region Actions - Answering

    internal override ShortcutAssignment Answer(OhmApp app) =>
        app.Device.CheckShortcutAssignment(Command, Keys, KeysTitle,
            Engines.OfferedCommands(app.RegisteredEngines(), app.Device.Platform));

    #endregion
}

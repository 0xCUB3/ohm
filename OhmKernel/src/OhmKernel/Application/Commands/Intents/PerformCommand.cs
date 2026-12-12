using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Runs `Command` in the window and page `Context` names, in one turn:
/// committing core state when the core owns the action, publishing
/// `PlatformActionRequested` when the host platform must act, and doing
/// nothing when the device does not offer the command or the window cannot
/// run it now.
public sealed record PerformCommand(ShortcutCommand Command, CommandContext Context) : Intent {
    #region Actions - Routing

    internal sealed override IReadOnlyList<Change> Route(OhmApp app) => app.Turn(changes => {
        var run = CommandExecution.Create(app, Context, changes);
        run.Perform(Command);
        app.Pages.RecoverShown(changes, app.Issue);
    });

    #endregion
}

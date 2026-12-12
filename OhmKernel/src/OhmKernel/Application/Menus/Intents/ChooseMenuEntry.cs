using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Runs the menu row `Choice` a platform's person chose, in the window and
/// page `Context` names, in one turn: the core commits what it owns and asks
/// the platform, through `PlatformActionRequested`, for what only the platform
/// can do. The choice checks afresh whether the action is still offered, or
/// available as a shortcut. A refusal the person should hear about is
/// published as `ShowRejectionNotice`, so no platform decides whether to
/// announce one.
public sealed record ChooseMenuEntry(MenuChoice Choice, CommandContext Context) : Intent {
    #region Actions - Routing

    internal sealed override IReadOnlyList<Change> Route(OhmApp app) => app.Turn(changes => {
        Choice.Perform(MenuTurn.Create(app, Context, changes));
        app.Pages.RecoverShown(changes, app.Issue);
    });

    #endregion
}

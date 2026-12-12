using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Runs one Site Controls `Action` in the window and page `Context` names, in
/// one turn: delegating to its `ShortcutCommand` when it wraps one, or running
/// its own behavior directly when it has no command.
public sealed record PerformSiteControlAction(SiteControlAction Action, CommandContext Context, SiteControlTarget? Target = null) : Intent {
    #region Actions - Routing

    internal sealed override IReadOnlyList<Change> Route(OhmApp app) => app.Turn(changes => {
        if (Target is { } target && (Context.WindowId != target.WindowId || Context.PageId != target.PageId
            || target.Require(app).SiteControlShowsError))
            throw new Rejected(new UnknownPage(target.PageId));
        var run = CommandExecution.Create(app, Context, changes);
        if (Target is null || run.Allows(Action)) run.Perform(Action);
        app.Pages.RecoverShown(changes, app.Issue);
    });

    #endregion
}

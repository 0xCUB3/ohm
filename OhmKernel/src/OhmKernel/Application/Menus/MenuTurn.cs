using OhmKernel.Contracts;

namespace OhmKernel.Application;

#region Types

/// What a menu turn had published when a row marked it: the changes waiting
/// in the app's pending batch, where a session commit announces what it did,
/// and how many the turn's own feed held.
internal sealed record MenuTurnMark(IReadOnlySet<Change> Pending, int Published);

#endregion

/// The turn a chosen menu row runs in: the app, the changes the turn
/// publishes, and the window and page the platform named. It commits intents
/// of every family the way their own routes do, asks the platform for what
/// only the platform can do, and announces a refusal the person should hear
/// about. What a row does is the row's own; nothing here is named for one.
internal sealed class MenuTurn {
    #region Variables

    /// The app the turn runs in.
    internal OhmApp App { get; }

    /// What the turn publishes.
    internal ChangeFeed Changes { get; }

    /// The window, page and reading direction the platform named.
    internal CommandContext Context { get; }

    /// The window that chose the row, when it is still open.
    internal Guid? WindowId { get; }

    #endregion

    #region Constructors

    private MenuTurn(OhmApp app, CommandContext context, ChangeFeed changes, Guid? windowId) {
        App = app;
        Context = context;
        Changes = changes;
        WindowId = windowId;
    }

    #endregion

    #region Actions - Creation

    /// The turn `ChooseMenuEntry` runs a choice in, for the window `context`
    /// names when it is open.
    internal static MenuTurn Create(OhmApp app, CommandContext context, ChangeFeed changes) {
        Guid? windowId = context.WindowId is { } id ? app.Device.OpenWindow(id)?.Id : null;
        return new(app, context, changes, windowId);
    }

    #endregion

    #region Actions - Committing

    /// Runs `command` as `PerformCommand` runs it, in this turn.
    internal void Perform(ShortcutCommand command) => CommandExecution.Create(App, Context, Changes).Perform(command);

    /// Commits `intent` when the session would take it, and answers whether
    /// it did. A refusal is announced when `announces`, and changes nothing.
    internal bool TryCommit(SessionIntent intent, bool announces) {
        if (App.Device.Attached(intent.WorkspaceId) is not { } workspace) return false;
        if (Device.Refusal(workspace, intent, App.Clock.Now, App.Pages) is { } refusal) {
            if (announces) Announce(refusal);
            return false;
        }
        intent.Commit(App, Changes);
        return true;
    }

    /// Commits a window intent in this turn.
    internal void Commit(WindowIntent intent) => App.Device.Handle(intent, App.DeviceTurn(Changes));

    /// Commits a page intent in this turn, and publishes the engines it
    /// changed.
    internal void Commit(PageIntent intent) {
        App.Pages.Handle(intent, new PageTurn(Changes, App.Issue, App.ClosePreparations));
        App.PublishEngines(Changes.Publish);
    }

    /// Commits a Space access intent in this turn.
    internal void Commit(SpaceAccessIntent intent) => App.Access.Handle(intent, Changes);

    /// Commits a shortcut intent in this turn, over the commands this device
    /// offers.
    internal void Commit(ShortcutIntent intent) =>
        App.Device.Handle(intent, new ShortcutTurn(Changes, Engines.OfferedCommands(App.RegisteredEngines(), App.Device.Platform)));

    /// Commits an intent about the manual setup in this turn.
    internal void Commit(SetupDraftIntent intent) => App.Device.Handle(intent, App.DeviceTurn(Changes));

    /// Commits a site permission intent in this turn.
    internal void Commit(SitePermissionIntent intent) => App.Device.Handle(intent, App.DeviceTurn(Changes));

    /// Commits a data deletion intent in this turn, after the guard its own
    /// route asks.
    internal void Commit(DataDeletionIntent intent) {
        intent.Guard(App.Device);
        App.DataDeletions.Handle(intent, Changes, App.Issue);
    }

    /// Commits an extension intent in this turn.
    internal void Commit(ExtensionIntent intent) => App.Extensions.Handle(intent, Changes, App.Issue);

    /// Commits an agent intent in this turn.
    internal void Commit(AgentIntent intent) => App.Device.Handle(intent, App.DeviceTurn(Changes));

    #endregion

    #region Actions - Reading

    /// What the turn has published so far, to read back with `ChangesSince`.
    internal MenuTurnMark Mark() => new(new HashSet<Change>(App.PendingChanges, ReferenceEqualityComparer.Instance),
        Changes.Published.Count);

    /// What the turn published since `mark`: what its commits announced in
    /// the app's pending batch, then its own feed's.
    internal IReadOnlyList<Change> ChangesSince(MenuTurnMark mark) => [
        .. App.PendingChanges.Where(change => !mark.Pending.Contains(change)), .. Changes.Published.Skip(mark.Published)
    ];

    #endregion

    #region Actions - Platform

    /// Unloads the tabs' pages, leaving their shown cards selected. On a
    /// platform that owns tab dismissal its page host handles the unload.
    internal void UnloadTabs(MenuSpace scope, IReadOnlyList<Guid> tabIds) {
        if (!scope.Platform.Tabs.ManagesTabPageResidency) {
            Request(new UnloadHostTabs(tabIds));
            return;
        }
        var tabs = tabIds.ToHashSet();
        App.Device.HoldUnloaded(scope.WorkspaceId, scope.Space, tabs, Changes);
        App.Pages.UnloadTabs(scope.WorkspaceId, scope.Space.Id, tabs, new PageTurn(Changes, App.Issue, App.ClosePreparations));
    }

    /// Asks the window that chose the row, or the application when no window
    /// did, to perform `action`.
    internal void Request(PlatformAction action) => Changes.Publish(new PlatformActionRequested(WindowId, action));

    /// Tells the person why `refusal` changed nothing, through the window
    /// that chose the row.
    internal void Announce(Rejection refusal) => Request(new ShowRejectionNotice(refusal));

    #endregion
}

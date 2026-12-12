using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// One turn's execution context for running a `ShortcutCommand` or
/// `SiteControlAction`. Resolves the issuing window, workspace, shown Space
/// and tab, and the command/shown page, commits core intents without
/// exceptions for expected outcomes, publishes `PlatformActionRequested` when
/// only the host platform can act, and builds Super Copy links.
internal sealed class CommandExecution {
    #region Variables

    private readonly OhmApp app;
    private readonly CommandContext context;
    private readonly ChangeFeed changes;
    private readonly Window? window;
    private readonly NativeSessionAuthority? workspace;
    private readonly SpaceState? shownSpace;
    private readonly TabState? shownTab;
    private readonly CommandPage? commandPage;
    private readonly CommandPage? shownPage;
    private readonly WindowCommandFacts? windowFacts;

    internal OhmApp App => app;
    internal ChangeFeed Changes => changes;
    internal Window? Window => window;
    internal Guid? WindowId => window?.Id ?? context.WindowId;
    internal NativeSessionAuthority? Workspace => workspace;
    internal Guid WorkspaceId => workspace?.WorkspaceId ?? Guid.Empty;
    internal SpaceState? ShownSpace => shownSpace;
    internal TabState? ShownTab => shownTab;
    internal CommandPage? CommandPage => commandPage;
    internal CommandPage? ShownPage => shownPage;
    internal Guid? CommandPageId => commandPage?.Id ?? context.PageId;
    internal InterfaceLayoutDirection LayoutDirection => context.LayoutDirection;
    internal bool IsPrivate => workspace?.IsPrivateBrowsing == true;
    internal bool IsShownSpaceLocked => workspace is not null && shownSpace is not null && workspace.IsLocked(shownSpace);

    #endregion

    #region Constructors

    private CommandExecution(OhmApp app, CommandContext context, ChangeFeed changes, Window? window,
        NativeSessionAuthority? workspace, SpaceState? shownSpace, TabState? shownTab, CommandPage? commandPage,
        CommandPage? shownPage, WindowCommandFacts? windowFacts) {
        this.app = app;
        this.context = context;
        this.changes = changes;
        this.window = window;
        this.workspace = workspace;
        this.shownSpace = shownSpace;
        this.shownTab = shownTab;
        this.commandPage = commandPage;
        this.shownPage = shownPage;
        this.windowFacts = windowFacts;
    }

    #endregion

    #region Actions - Creation

    /// Captures the window, Space, tab, and page that `context` targets inside
    /// an active `OhmApp.Turn`.
    internal static CommandExecution Create(OhmApp app, CommandContext context, ChangeFeed changes) {
        Window? window = context.WindowId is { } windowId ? app.Device.OpenWindow(windowId) : null;
        Page? explicitPage = context.PageId is { } pageId ? app.Pages.Hosted(pageId) : null;
        NativeSessionAuthority? workspace = window is not null
            ? app.Device.Attached(window.WorkspaceId)
            : explicitPage is not null
                ? app.Device.Attached(explicitPage.WorkspaceId)
                : null;
        SpaceState? shownSpace = null;
        TabState? shownTab = null;
        WindowCommandFacts? windowFacts = null;
        if (window is not null && workspace is not null) {
            var session = workspace.Current;
            Guid spaceId;
            Guid? tabId;
            lock (app.Device.Gate) {
                spaceId = window.ShownSpaceId;
                tabId = window.Tab(spaceId);
                windowFacts = window.CommandFacts(session, workspace.IsPrivateBrowsing);
            }
            shownSpace = Device.Available(session, spaceId);
            shownTab = shownSpace is not null && tabId is { } shownId
                ? shownSpace.Tabs.FirstOrDefault(tab => tab.Id == shownId)
                : null;
        } else {
            shownSpace = explicitPage is not null && workspace is not null
                ? Device.Available(workspace.Current, explicitPage.SpaceId)
                : null;
        }
        Page? tabPage = window is not null && workspace is not null && shownTab is not null
            ? app.Pages.PageShowing(workspace.WorkspaceId, window.Id, shownTab.Id)
            : null;
        Page? rawCommandPage = explicitPage ?? tabPage;
        // A Peek page has no tab, so page-wide controls such as Reader,
        // translation, inspector, and content blocking still target the tab's
        // shown page underneath.
        Page? rawShownPage = explicitPage is { TabId: not null } ? explicitPage : tabPage ?? explicitPage;
        CommandPage? commandPage = rawCommandPage is not null ? new(rawCommandPage, context.PageFacts) : null;
        CommandPage? shownPage = ReferenceEquals(rawShownPage, rawCommandPage)
            ? commandPage
            : rawShownPage is not null ? new(rawShownPage, context.PageFacts) : null;
        return new(app, context, changes, window, workspace, shownSpace, shownTab, commandPage, shownPage, windowFacts);
    }

    #endregion

    #region Actions - Dispatch

    /// Whether the current window and page state allow `command` to run.
    internal bool Allows(ShortcutCommand command) {
        if (commandPage is { TabId: null } && command.ActsOnPage) {
            var transientFacts = new WindowCommandFacts(
                ShowsSpace: shownSpace is not null,
                IsPrivate: IsPrivate,
                ShownTab: null,
                HasArchivedTabs: shownSpace?.ArchivedTabs.Count > 0,
                HasSplitCandidate: false,
                CardCount: 0,
                HasOpenFolder: false);
            var effectivePage = context.PageFacts ?? new CommandPageFacts(HasDocument: commandPage.DocumentAddress is not null);
            return command.IsAvailable(transientFacts, effectivePage);
        }
        if (windowFacts is not null) {
            return command.IsAvailable(windowFacts, context.PageFacts);
        }
        return command.RunsWithoutWindow;
    }

    /// Runs `command` if this platform and registered engines offer it and the
    /// current window and page allow it.
    internal void Perform(ShortcutCommand command) {
        var offered = app.RegisteredEngines().Offered;
        if (!command.IsOffered(app.Device.Platform, offered.Contains) || !Allows(command)) return;
        command.Perform(this);
    }

    /// Site Controls uses the current page's engine and the command's window and page facts.
    internal bool Allows(SiteControlAction action) =>
        CommandPage is { } page && !page.Page.SiteControlShowsError
        && action.IsOffered(app.Device.Platform, page.Supports)
        && (action.Command is { } command ? Allows(command) : action.IsAvailable(this));

    /// Runs `action` if this platform and registered engines offer it.
    internal void Perform(SiteControlAction action) {
        var offered = app.RegisteredEngines().Offered;
        if (!action.IsOffered(app.Device.Platform, offered.Contains)) return;
        action.Perform(this);
    }

    #endregion

    #region Actions - Committing

    /// Draws a fresh identity from the core's identity source.
    internal Guid NextId() => app.Ids.Next();

    /// Publishes `action` for the issuing window (or the application when
    /// `WindowId` is null).
    internal void Request(PlatformAction action) => changes.Publish(new PlatformActionRequested(WindowId, action));

    /// Dry-runs `intent` through `Device.Refusal` and commits it when accepted;
    /// when refused and `announcesRejection` is set, publishes
    /// `ShowRejectionNotice` instead of throwing.
    internal bool TryCommit(SessionIntent intent, bool announcesRejection = false) {
        if (workspace is null) return false;
        if (Device.Refusal(workspace, intent, app.Clock.Now, app.Pages) is { } refusal) {
            if (announcesRejection) Request(new ShowRejectionNotice(refusal));
            return false;
        }
        intent.Commit(app, changes);
        return true;
    }

    /// Runs a window intent inside the current turn.
    internal void CommitWindow(WindowIntent intent) => app.Device.Handle(intent, app.DeviceTurn(changes));

    /// Runs a page intent inside the current turn and updates the published
    /// engine roster if needed.
    internal void CommitPage(PageIntent intent) {
        app.Pages.Handle(intent, new PageTurn(changes, app.Issue, app.ClosePreparations));
        app.PublishEngines(changes.Publish);
    }

    /// Runs a data deletion intent inside the current turn.
    internal void CommitDataDeletion(DataDeletionIntent intent) => app.DataDeletions.Handle(intent, changes, app.Issue);

    #endregion

    #region Actions - Capabilities and Links

    /// Checks a host-supplied page fact, defaulting to `defaultWhenAbsent`
    /// when `CommandPageFacts` was omitted.
    internal bool PageAllows(Func<CommandPageFacts, bool> predicate, bool defaultWhenAbsent = true) =>
        context.PageFacts is null ? defaultWhenAbsent : predicate(context.PageFacts);

    /// Whether the shown page's engine supports `capability`, or when no page
    /// exists, whether the default engine supports it.
    internal bool SupportsEngineCapability(EngineCapability capability) =>
        shownPage?.Supports(capability) ?? app.Engines.Default?.Supports(capability) == true;

    /// Cleans `url` through `LinkToCopy` and formats its Markdown through
    /// `CopiedLink.Of`.
    internal CopiedLink MakeCopiedLink(string url, string? title) => CopiedLink.FromUrl(app, url, title);

    #endregion
}

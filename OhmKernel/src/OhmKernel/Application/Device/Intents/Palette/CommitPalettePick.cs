using OhmKernel.Application;
using OhmKernel.Domain;

namespace OhmKernel.Contracts;

/// Commits a palette pick and learns only after the turn accepts it.
/// `Origin`: The frozen source of the pick.
/// `Text`: The typed text that ranked the pick.
/// `Target`: The concrete subject to act on.
/// `Opening`: The opening the person chose.
/// `Remember`: The memory bound to the picked row, when it can learn.
public sealed record CommitPalettePick(PaletteOrigin Origin, string Text, PalettePickTarget Target, PaletteOpening Opening,
    RememberPalettePick? Remember) : Intent {
    #region Actions - Routing

    /// Checks the live source, commits once, then learns in the original Space.
    internal override IReadOnlyList<Change> Route(OhmApp app) => app.Turn(changes => {
        var (_, workspace, space) = app.Device.PaletteSource(Origin, app.Pages, followsWindow: true, allowsLocked: false);
        var context = new PaletteCommitContext(app, changes, workspace, space);
        if (Remember is { } remember && (remember.Origin != Origin || remember.Text != Text || !Target.AllowsMemory(remember, context)))
            throw new Rejected(new PaletteSourceChanged(Origin.WindowId));
        Target.Apply(this, context);
        Remember?.Record(app.Device, app.Clock.Now);
    });

    #endregion

    #region Actions - Selection

    /// Shows a tab still in the Space where it ranked.
    internal void ShowTab(Guid tabId, PaletteCommitContext context) {
        if (!context.Space.Tabs.Any(tab => tab.Id == tabId)) throw new Rejected(new UnknownTab(tabId));
        var app = context.App;
        new ShowTab(Origin.WindowId, Origin.SpaceId, tabId).Apply(app.Device, app.DeviceTurn(context.Changes));
        app.Pages.RecoverShown(context.Changes, app.Issue);
    }

    /// Restores a tab through the session's archive operation.
    internal void Restore(Guid tabId, PaletteCommitContext context) =>
        new RestoreArchivedTab(context.Workspace.WorkspaceId, Origin.WindowId, Origin.SpaceId, tabId).Commit(context.App, context.Changes);

    /// Moves the palette's window to a Space that is still available.
    internal void ShowSpace(Guid spaceId, PaletteCommitContext context) {
        if (Device.Available(context.Workspace.Current, spaceId) is null) throw new Rejected(new UnknownSpace(spaceId));
        var app = context.App;
        new ShowSpace(Origin.WindowId, spaceId).Apply(app.Device, app.DeviceTurn(context.Changes));
        app.Pages.RecoverShown(context.Changes, app.Issue);
    }

    #endregion

    #region Actions - Opening

    /// Uses the selected opening's commit behavior.
    internal void Open(PaletteAddressTarget target, PaletteCommitContext context) => Opening.Apply(this, target, context);

    /// Projects an opening owned by the host.
    internal PaletteNativeOpenMove Native(PaletteAddressTarget target) =>
        new(Origin, target.Address, Opening, Remember, Fallback(target)?.HttpFallback);

    /// Opens through the origin's default navigation path.
    internal void OpenHere(PaletteAddressTarget target, PaletteCommitContext context) {
        if (OpenRouted(target, context, foreground: true)) return;
        if (Origin.Surface.StartsNewTab || Origin.TabId is not { } tabId) {
            OpenNewTabInSource(target, context);
            return;
        }
        var app = context.App;
        var workspaceId = context.Workspace.WorkspaceId;
        if (Origin.PageId is { } pageId && Origin.Surface.FollowsWindow) {
            var turn = new PageTurn(context.Changes, app.Issue, app.ClosePreparations);
            Navigate.Load(app.Pages, turn, pageId, (provider, internalPages) =>
                AddressResolution.Held(target.Address, internalPages)
                ?? AddressResolution.Loading(target.Address, provider, internalPages), Fallback(target));
            app.PublishEngines(context.Changes.Publish);
            return;
        }
        if (app.Pages.PageShowing(workspaceId, Origin.WindowId, tabId) is not null)
            throw new Rejected(new PaletteSourceChanged(Origin.WindowId));
        new NavigateTab(workspaceId, Origin.SpaceId, tabId, target.Address) { ReplacesUnhostedPage = true }.Commit(app, context.Changes);
        ArmFallback(target, context, tabId);
    }

    /// Uses the session's foreground path, which can reuse a Start Page.
    internal void OpenNewTab(PaletteAddressTarget target, PaletteCommitContext context) {
        if (!OpenRouted(target, context, foreground: true)) OpenNewTabInSource(target, context);
    }

    private void OpenNewTabInSource(PaletteAddressTarget target, PaletteCommitContext context) {
        var app = context.App;
        var workspaceId = context.Workspace.WorkspaceId;
        var shown = app.Device.Opened(Origin.WindowId).Tab(Origin.SpaceId);
        var fresh = app.Ids.Next();
        new OpenAddress(workspaceId, Origin.WindowId, Origin.SpaceId, fresh, target.Address, PlacesAsNewTab: true)
            .Commit(app, context.Changes);
        var opened = shown is { } tab && context.Space.Tabs.Any(candidate => candidate.Id == tab && candidate.IsStartPage) ? tab : fresh;
        ArmFallback(target, context, opened);
    }

    /// Opens the address behind the currently shown tab.
    internal void OpenBackground(PaletteAddressTarget target, PaletteCommitContext context) {
        if (OpenRouted(target, context, foreground: false)) return;
        var app = context.App;
        var tab = app.Ids.Next();
        new OpenTab(context.Workspace.WorkspaceId, Origin.WindowId, Origin.SpaceId, tab,
            new TabContent(target.Address, View: null, Title: null), TabPlacement.Current, AfterTabId: Origin.TabId,
            Shows: false, PlacesAsNewTab: true, SavesInSavedFolder: true).Commit(app, context.Changes);
        ArmFallback(target, context, tab);
    }

    /// Sends a matching address to another Space while honoring the palette's foreground or background choice.
    private bool OpenRouted(PaletteAddressTarget target, PaletteCommitContext context, bool foreground) {
        var app = context.App;
        if (app.Device.InternalLinkDestination(context.Workspace, context.Space.Id, target.Address) is not { } space) return false;
        var tab = app.Ids.Next();
        Device.OpenRoutedLink(app, context.Changes, context.Workspace.WorkspaceId, Origin.WindowId, space, tab, target.Address, foreground);
        ArmFallback(target, context, tab, space);
        return true;
    }

    /// Opens the address beside the origin tab.
    internal void OpenSplit(PaletteAddressTarget target, PaletteCommitContext context) {
        if (Origin.TabId is not { } source) throw new Rejected(new PaletteOpeningUnavailable(Opening));
        var app = context.App;
        var tab = app.Ids.Next();
        new OpenLinkInSplit(context.Workspace.WorkspaceId, Origin.WindowId, Origin.SpaceId, tab, source, target.Address)
            .Commit(app, context.Changes);
        ArmFallback(target, context, tab);
    }

    /// Carries a validated fallback to the tab's first matching load.
    private void ArmFallback(PaletteAddressTarget target, PaletteCommitContext context, Guid tabId, Guid? spaceId = null) {
        if (Fallback(target) is { } fallback)
            context.App.Pages.ExpectPaletteLoad(context.Workspace.WorkspaceId, Origin with { SpaceId = spaceId ?? Origin.SpaceId }, tabId,
                fallback);
    }

    /// The fallback applies only to the exact scheme and address produced by the typed text.
    private AddressResolution? Fallback(PaletteAddressTarget target) =>
        target.HttpFallback is { } http && AddressResolution.Schemeless(Text) is { } typed
            && typed.Url == target.Address && typed.HttpFallback == http ? typed : null;

    #endregion
}

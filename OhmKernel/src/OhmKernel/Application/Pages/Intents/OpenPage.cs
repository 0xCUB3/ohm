using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Opens a page for a tab, or for a transient request when `TabId` is null, in
/// a Space of a workspace attached to this device, hosted by an open window.
/// `Transient` says how a page with no tab presents. `OpenerPageId` names the
/// page that opened this one, when one did: a link the person followed from
/// it into a new tab, a Peek or a split. A new tab's page remembers the tab
/// its opener's page belongs to, which going back from its first entry returns
/// to. A page opens on the engine chosen for the site its tab shows
/// (`ChooseSiteEngine`) when that engine is registered, and otherwise on the
/// default engine unless links keep their source's engine. Sign-in windows
/// stay on the source's engine. That engine is asked to
/// create it, once it took the site's sign-in along from the engine the page
/// would open on without the choice (see `SignInCarries`). `OpenerTabId` names
/// the tab instead when it has no page, as for a link the person followed from
/// a chat in Ask: the new tab goes back to it the same way, while it is in the
/// Space, and no page chooses its engine. Refused when the workspace, Space or window
/// is not there, the Space is locked or being deleted, the window already
/// hosts a page for the tab, or no engine is the default.
public sealed record OpenPage(Guid PageId, Guid WorkspaceId, Guid SpaceId, Guid? TabId, Guid WindowId,
    TransientPresentation? Transient = null, Guid? OpenerPageId = null, Guid? OpenerTabId = null) : PageIntent {
    #region Actions - Pages

    /// A tab's page restores what the tab's last page kept, when it closed
    /// keeping its state on the same engine at the address the tab shows. It
    /// takes on that page's history too, and the tab that opened it, and opens
    /// on the engine of the entry that history shows, so going back and
    /// forward reach every engine the tab went through. A history the tab's archive brought back across a
    /// relaunch expects the platform to restore that engine's history. A page
    /// that comes back so keeps its engine's own sign-in. An agent's hidden
    /// copy stays on the engine of the page it copies.
    internal override void Apply(Pages pages, PageTurn turn) => Create(pages, turn, quickWindowFrameId: null);

    internal void Create(Pages pages, PageTurn turn, Guid? quickWindowFrameId, bool standalone = false) {
        if (pages.IsOpen(PageId)) throw new Rejected(new DuplicatePage(PageId));
        var workspace = pages.Device.Workspace(WorkspaceId);
        if (!standalone) pages.Device.Opened(WindowId);
        if (standalone && pages.Device.Persistent()?.WorkspaceId != WorkspaceId)
            throw new Rejected(new WindowNotOpen(WindowId));
        var space = pages.Hosting(workspace, SpaceId);
        pages.RequireUnowned(WorkspaceId, WindowId, TabId, moving: null);
        var tab = space.Tabs.FirstOrDefault(held => held.Id == TabId);
        var opener = pages.Opener(OpenerPageId, WorkspaceId, space);
        var openerTabId = opener?.TabId ?? space.Tabs.FirstOrDefault(held => held.Id == OpenerTabId && held.Id != TabId)?.Id;
        var history = TabId is { } kept && opener is null ? pages.KeptHistory(WorkspaceId, space, kept) : null;
        var (opening, signIn) = pages.Opening(space, tab, opener);
        var engine = (history?.History.Engine is { } shown ? pages.Engines.Registered(shown) : null)
            ?? opening ?? throw new Rejected(new EngineNotRegistered());
        var page = new Page(PageId, engine, space.ProfileId, WorkspaceId, space.Id, TabId, WindowId, Transient,
            openedByPage: opener is not null, openerTabId: TabId is null ? null : openerTabId ?? history?.OpenerTabId,
            signIn: signIn);
        if (!page.IsHidden && page.SignIn.Stage == SignInStage.None && Transient?.PresentsOwnPopups != true)
            page.LeaveOpenersEngine();
        page.QuickWindowFrameId = quickWindowFrameId;
        pages.Add(page);
        var restore = TabId is { } tabId ? pages.Restorable(WorkspaceId, space, tabId, engine.Kind) : null;
        if (restore is not null) page.Restoring(restore.Url);
        if (history is { } resumed) page.Resume(resumed.History, restores: restore is not null || resumed.Archived);
        turn.Changes.Publish(new PageOpened(page.State));
        if (restore is null && history is null
            && pages.OpensWithSignIn(page, opener?.Engine ?? pages.Engines.Default, tab?.Url, opener?.DocumentAddress, turn)) return;
        turn.Issue(engine, new CreatePage(page.Id, page.ProfileId, workspace.IsPrivateBrowsing, quickWindowFrameId ?? page.WindowId, restore));
    }

    #endregion
}

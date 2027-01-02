using OhmKernel.Contracts;
using OhmKernel.Domain;

namespace OhmKernel.Application;

#region Types

/// What one page intent or engine report needs: where it publishes what it
/// changed, and where it hands the engine commands it causes, which reach
/// their engines once the core lets go of its lock.
internal sealed record PageTurn(ChangeFeed Changes, Action<Engine, EngineCommand> Issue, ClosePreparations Closing);

#endregion

/// The pages this device hosts: which tab or transient request owns each, the
/// window that hosts it, the engine that hosts it and the live state its
/// engine reports. Never saved or synced. The platform decides when a page
/// opens or goes; the core decides whether it may, and on which engine, and
/// asks the engine to create, load and close it. A page that asks to close
/// itself, and one its engine closes on its own authority, close what owns
/// them as the core decides (see `CloseOwner`). A page opens on the engine
/// chosen for the site its tab shows, when that engine is registered. For any
/// other site, a new tab uses the default engine unless the person chose to
/// keep links on the source tab's engine. A window or tab an engine opened by
/// itself, such as a script's popup, runs on its opener's engine, whatever the
/// site's choice, and stays there unless a link without an opener opened it.
/// A page moves to another engine when the person asks, when the person asks
/// for an address of a site chosen for another engine, when a page that need
/// not stay with its opener heads or is redirected to such a site, or when the
/// person accepts an offer to try protected media on another engine. A
/// requested move first lets the current document refuse leaving through
/// beforeunload.
///
/// A window hosts one page for a tab. The Mac's windows over one workspace
/// share one runtime store, so a second window shows the page the first opened
/// and never opens its own; each iPad scene keeps pages of its own, so two
/// scenes showing one tab each host a page for it.
///
/// Each page intent and engine report carries its own logic, which reads and
/// changes the pages through the state and rules kept here. A page's report
/// is stamped with the core's `clock`, and a visit it records takes its
/// identity from `ids`.
internal sealed partial class Pages(Device device, Engines engines, IClock clock, IIdSource ids, DataDeletions deletions,
    Action<DateTimeOffset?> scheduleIdleExpiry) {
    #region Types

    private sealed record TabMembership(IReadOnlyList<TabState> Tabs, IReadOnlyList<TabState>? OwnerTabs,
        IReadOnlyList<ArchivedTabState>? Archive, Dictionary<Guid, TabState> SidebarTabs, HashSet<Guid> ArchivedIds);

    #endregion

    #region Static Variables

    /// The most restore states the core holds; past it, the oldest goes.
    private const int MaximumRestoreStates = 64;
    private static readonly TimeSpan QuickWindowHandoffLifetime = TimeSpan.FromSeconds(30);

    #endregion

    #region Variables

    private readonly Dictionary<Guid, Page> open = [];
    private readonly Dictionary<Guid, HashSet<Guid>> activeAgents = [];
    private readonly Dictionary<(Guid WorkspaceId, Guid SpaceId), TabMembership> memberships = [];
    private readonly HashSet<(Guid WorkspaceId, Guid SpaceId)> retainedSpaces = [];
    private bool retainedTabsChanged;

    /// What each Quick Window or Peek page its owner unloaded showed last, by
    /// page, so its window can still keep or archive it. A page is remembered
    /// until the session keeps or archives it, its owner releases it for good
    /// or its workspace closes, so the list holds no more than the transient
    /// windows still open.
    private readonly Dictionary<Guid, TransientPage> unloaded = [];
    /// What each tab's last page kept when it closed keeping its state, which
    /// the tab's next page restores. Memory only, never saved or synced; a tab
    /// that closes, is archived or loses its Space loses it.
    private readonly Dictionary<(Guid WorkspaceId, Guid TabId), (Guid SpaceId, EngineKind Engine, PageRestoreState State)> restoreStates = [];
    /// The pages asked to close keeping their state, until their engine says
    /// they are gone.
    private readonly Dictionary<Guid, (Engine Engine, Guid WorkspaceId, Guid SpaceId, Guid TabId)> keeping = [];
    private readonly List<(Guid WorkspaceId, Guid TabId)> restoreOrder = [];
    /// The history each tab's last page held when it closed keeping its
    /// state, which the tab's next page takes on, with the page that held it,
    /// whose engines may still hand back what they kept, or an empty identity
    /// for one the tab's archive brought back across a relaunch, and the tab
    /// that opened the tab, which a relaunch forgets. Gone with the tab, its
    /// Space or its workspace, as what the tab kept is.
    private readonly Dictionary<(Guid WorkspaceId, Guid TabId), (Guid SpaceId, Guid PageId, PageHistory History, Guid? OpenerTabId)>
        histories = [];
    private readonly List<(Guid WorkspaceId, Guid TabId)> historyOrder = [];
    /// The tab groups extensions made of the pages, by identity, each shown as
    /// the folder of the same identity, starting from those of the persistent
    /// session the device store kept; see `PageGroup`.
    private readonly Dictionary<Guid, PageGroup> groups =
        device.KeptTabGroups().ToDictionary(record => record.Id, record => new PageGroup(record));

    /// The device whose workspaces and windows the pages belong to, and whose
    /// site choices pick their engines.
    internal Device Device => device;

    /// The engines pages open on.
    internal Engines Engines => engines;

    /// What takes a site's sign-in along as a page moves between engines.
    internal SignInCarries SignIns { get; } = new(device, deletions, ids, clock);

    /// The core's clock, which stamps what a page records.
    internal IClock Clock => clock;

    /// Where what a page records takes its identity.
    internal IIdSource Ids => ids;

    internal DateTimeOffset QuickWindowHandoffDeadline => clock.Now + QuickWindowHandoffLifetime;

    /// Every page the core hosts.
    public IReadOnlyCollection<Page> All => open.Values;

    /// The engines a page is open on.
    public IReadOnlySet<EngineKind> HostingEngines {
        get {
            var kinds = new HashSet<EngineKind>();
            foreach (var page in open.Values) kinds.Add(page.Engine.Kind);
            return kinds;
        }
    }

    /// Whether the engine new pages open on shows internal pages, such as an
    /// engine's settings.
    public bool OpensInternalPages => engines.Default?.Supports(EngineCapability.InternalPages) == true;

    #endregion

    #region Actions - Messages

    /// Runs one page intent, which publishes what it changed to the turn's
    /// `Changes` and hands the engine commands it causes to its `Issue`.
    public void Handle(PageIntent intent, PageTurn turn) => intent.Apply(this, turn);

    /// Applies what `engine` saw happen to one of its pages. A report about a
    /// page the core no longer knows, one another engine hosts, or one that
    /// would move a page backwards changes nothing. What the engine shows, a
    /// failure and a commit that ends it change the page's live state, which
    /// is published only when it differs. A finished navigation is recorded
    /// once per document in the Space the page lives in, and an icon reported
    /// for a recorded document goes to the page's tab; either waits while a
    /// transaction holds the workspace's session. A page whose renderer
    /// stopped comes back by the core's crash recovery.
    public void Report(PageEvent report, Engine engine, PageTurn turn) {
        var page = Hosted(report.PageId);
        bool ranMedia = page?.RunsMedia == true;
        report.Apply(this, engine, turn);
        // An overdue blank page may just have received its first document.
        if (page?.HiddenSince is { } hidden && !page.RunsMedia && ReferenceEquals(page.Engine, engine)
            && engine.Supports(EngineCapability.PageResidency) && device.Platform.Tabs.IdleUnloadAfter?.Invoke(engine.Kind) is { } idle
            && (ranMedia || clock.Now - hidden >= idle && CanUnload(page)))
            KeepWithinLiveBudget(turn);
    }

    #endregion

    #region Actions - Engines

    /// Moves the page to the entry `entryId` names in its history. Its engine
    /// goes to an entry it holds itself. An entry another engine held takes
    /// the page back to that engine, once the page's before-unload decision
    /// allows it. An entry of the page's own engine that it no longer holds
    /// loads afresh there, as itself. A page its engine does not hold yet
    /// goes nowhere.
    internal void Traverse(Page page, Guid entryId, PageTurn turn) {
        if (page.Phase != PagePhase.Live) return;
        if (page.History.Holds(entryId)) {
            page.History.Go(entryId);
            turn.Issue(page.Engine, new GoToHistoryEntry(page.Id, entryId));
        } else if (page.History.Returns(entryId)) {
            turn.Closing.Return(page, entryId, turn);
        } else if (page.History.Reaches(entryId)) {
            LoadAfresh(page, entryId, turn);
        }
    }

    /// Loads the entry `entryId` names afresh on the page's own engine.
    private void LoadAfresh(Page page, Guid entryId, PageTurn turn) {
        PageHistoryEntry? entry = null;
        Update(page, turn.Changes, () => entry = page.History.Load(entryId));
        turn.Issue(page.Engine, new LoadPage(page.Id, entry!.Url, entry.Id));
    }

    /// Takes the page back to the engine that held the entry `entryId` names.
    /// Its engine closes it, keeping its history for the run the page leaves,
    /// and the entry's engine creates it again, restoring the history it kept
    /// and going to the entry, or loading the entry afresh when it kept none.
    /// An entry whose engine this device no longer registers loads afresh on
    /// the page's own engine.
    internal void Return(Page page, Guid entryId, PageTurn turn) {
        if (page.History.Entry(entryId) is not { } entry) return;
        if (engines.Registered(page.History.EngineOf(entryId)!) is not { } engine) {
            LoadAfresh(page, entryId, turn);
            return;
        }
        var (_, restore, load) = page.History.Return(entryId);
        var address = restore?.Url ?? entry.Url;
        Enter(page, engine, address, restore, turn, () => page.Return(engine, address, load?.Id));
    }

    /// Closes the page on the engine it leaves and creates it on `engine`,
    /// where it heads to `address`, once `engine` has taken the site's sign-in
    /// along (see `SignInCarries`). `arrive` is the page's own move.
    private void Enter(Page page, Engine engine, string? address, PageRestoreState? restore, PageTurn turn, Action arrive) {
        var (from, document) = (page.Engine, page.DocumentAddress);
        var carries = page.Phase == PagePhase.Live && SignIns.Begin(page, from, engine, address, document, turn.Issue);
        if (page.IsAtEngine) turn.Issue(from, new ClosePage(page.Id, KeepsState: true));
        Update(page, turn.Changes, () => {
            arrive();
            page.AwaitCreation(restore);
        });
        if (!carries) Create(page, turn.Issue);
    }

    /// Asks the engine of a page that waits for it to create it.
    internal void Create(Page page, Action<Engine, EngineCommand> issue) => issue(page.Engine, new CreatePage(page.Id, page.ProfileId,
        device.Workspace(page.WorkspaceId).IsPrivateBrowsing, page.NativeWindowId, page.TakeCreation()));

    /// Closes the page on its engine, which hands back its history for the
    /// run the page leaves, and creates it on `engine`, which loads `address`
    /// once it has created it, then publishes the move and why it happened.
    internal void Rehost(Page page, Engine engine, string? address, RehostReason reason, PageTurn turn) {
        var from = page.Engine;
        Enter(page, engine, address, restore: null, turn, () => page.Rehost(engine, address, reason));
        turn.Changes.Publish(new PageRehosted(page.Id, page.SpaceId, address is null ? null : new WebAddress(address).Origin, from.Kind,
            engine.Kind, reason));
    }

    /// The page heads to another document at `url`. A site chosen for another
    /// registered engine moves the page there, which loads it instead. A page
    /// that stays with its opener stays, and so does a navigation that replays
    /// the page's history: going back or forward is not a new navigation. So
    /// does one within the site the person moved the page's engine on. A
    /// redirect moves the page once in a navigation, and never one that goes
    /// back or forward. True when the page moved.
    internal bool Head(Page page, string url, bool redirected, PageTurn turn) {
        if (page.StaysWithOpener || page.History.Replays(url) || redirected && !page.FollowsRedirects
            || Shown(page) is not { } space || Destined(page, space, url) is not { } chosen) return false;
        var crossed = redirected || page.Crossed;
        Rehost(page, chosen, url, RehostReason.SiteChoice, turn);
        if (crossed) page.Cross();
        return true;
    }

    /// A transient page starts on its source's engine. A new tab follows its
    /// site's choice first, except when it continues the source's sign-in.
    internal (Engine? Engine, SignInWatch? SignIn) Opening(SpaceState space, TabState? tab, Page? opener) {
        var chosen = Chosen(space, tab);
        if (opener is null) return (chosen ?? engines.Default, null);
        if (tab is null) return (opener.Engine, null);
        if (opener.SignIn.ForLink(tab.Url, chosen) is { } signIn) return (opener.Engine, signIn);
        return (chosen ?? LinkEngine(opener), null);
    }

    /// The fallback for a link with no site choice. Private windows follow
    /// the same app preference as the persistent workspace.
    private Engine? LinkEngine(Page source) =>
        (device.PersistentPreferences() ?? device.Attached(source.WorkspaceId)?.Current.AppPreferences ?? AppPreferences.Default)
            .KeepsLinksInSameEngine ? source.Engine : engines.Default;

    /// Starts taking the sign-in along to `page`, which just opened on the
    /// engine chosen for the site `tab` shows, from the one that runs in the
    /// app, whichever would have opened it without the choice. True when the
    /// page waits for it. Only an engine that makes its pages in its own time
    /// can wait, and only one that runs in the app is read, since reading
    /// another could start it. A link within the site, from `opener` on the
    /// chosen engine already, takes nothing: the person uses the site there.
    internal bool OpensWithSignIn(Page page, SpaceState space, TabState? tab, Page? opener, PageTurn turn) {
        if (page.Engine.Kind.RunsInApp || !ReferenceEquals(Chosen(space, tab), page.Engine)
            || engines.All.FirstOrDefault(engine => engine.Kind.RunsInApp) is not { } left) return false;
        bool continues = ReferenceEquals(opener?.Engine, page.Engine);
        if (continues && SignInSite.Of(tab?.Url)?.Holds(opener?.DocumentAddress) == true
            || !SignIns.Begin(page, left, page.Engine, tab?.Url, continues ? null : opener?.DocumentAddress, turn.Issue))
            return false;
        page.AwaitCreation(restore: null);
        return true;
    }

    /// The page `pageId` names as the opener of a new page in `space` of
    /// `workspaceId`: one the core hosts in that workspace and the Space's
    /// profile. Null for none, or for one the core no longer hosts, which
    /// leaves the new page to the site's choice.
    internal Page? Opener(Guid? pageId, Guid workspaceId, SpaceState space) =>
        pageId is { } id && Hosted(id) is { } opener && opener.WorkspaceId == workspaceId && opener.ProfileId == space.ProfileId
            ? opener
            : null;

    /// The registered engine chosen for the site `tab` shows, or null when
    /// none is, or for a page without a tab, which opens before it has an
    /// address.
    internal Engine? Chosen(SpaceState space, TabState? tab) => tab?.Url is { } url ? Chosen(space, url) : null;

    /// The registered engine chosen in `space` for the site `url` belongs to,
    /// or null when none is. The person's choice comes first; a protected
    /// video service otherwise opens in an engine that plays its media.
    internal Engine? Chosen(SpaceState space, string url) =>
        new WebAddress(url).Origin is { } origin ? Chosen(space, origin) : null;

    private Engine? Chosen(SpaceState space, SiteOrigin origin) {
        if (device.ChosenEngine(space.Id, origin) is { } kind) return engines.Registered(kind);
        return ProtectedMediaService.Serving(origin) is not null ? engines.PlayingProtectedMedia(except: null) : null;
    }

    /// A link can already be loading on its source's engine when the adapter
    /// learns it has no opener. Apply the same fallback as a new tab, including
    /// on its opening redirects. Later navigations follow site rules alone.
    internal Engine? Destined(Page page, SpaceState space, string url) {
        if (page.KeepsEngine(url) || new WebAddress(url).Origin is not { } origin) return null;
        if (page.StaysWithOpener && (page.SignIn.Stage != SignInStage.None || page.Transient?.PresentsOwnPopups == true)) return null;
        var chosen = Chosen(space, origin);
        if (chosen is null && page.OpeningLink == Page.LinkOpening.Detached && page.SignIn.Stage == SignInStage.None)
            chosen = LinkEngine(page);
        return ReferenceEquals(chosen, page.Engine) ? null : chosen;
    }

    /// The registered engine `origin`'s pages open on in `spaceId` when nobody
    /// chose one for it there.
    internal Engine? Usual(Guid spaceId, SiteOrigin origin) =>
        (device.InheritedEngine(spaceId, origin) is { } kind ? engines.Registered(kind) : null)
            ?? (ProtectedMediaService.Serving(origin) is not null ? engines.PlayingProtectedMedia(except: null) : null)
            ?? engines.Default;

    #endregion

    #region Actions - Workspaces

    /// A workspace closed: each of its pages is gone at once, and its engine
    /// closes what it still holds afterwards, keeping nothing. What its Quick
    /// Window or Peek pages showed when their owners unloaded them is
    /// forgotten too.
    public void Drop(Guid workspaceId, ChangeFeed changes, Action<Engine, EngineCommand> issue) {
        ArgumentNullException.ThrowIfNull(changes);
        ArgumentNullException.ThrowIfNull(issue);
        foreach (var key in memberships.Keys)
            if (key.WorkspaceId == workspaceId) memberships.Remove(key);
        retainedSpaces.RemoveWhere(key => key.WorkspaceId == workspaceId);
        foreach (var page in open.Values.Where(page => page.WorkspaceId == workspaceId).ToArray()) {
            open.Remove(page.Id);
            changes.Publish(new PageRemoved(page.Id));
            if (page.IsAtEngine) issue(page.Engine, new ClosePage(page.Id, KeepsState: false));
        }
        foreach (var remembered in unloaded.Values.Where(remembered => remembered.WorkspaceId == workspaceId).ToArray())
            unloaded.Remove(remembered.Id);
        foreach (var key in keeping.Where(entry => entry.Value.WorkspaceId == workspaceId).Select(entry => entry.Key).ToArray())
            keeping.Remove(key);
        foreach (var key in restoreStates.Keys.Where(key => key.WorkspaceId == workspaceId).ToArray()) Forget(key);
        foreach (var key in histories.Keys.Where(key => key.WorkspaceId == workspaceId).ToArray()) ForgetHistory(key);
        foreach (var group in groups.Values.Where(group => group.WorkspaceId == workspaceId).ToArray()) {
            if (group.Persists) group.Detach();
            else groups.Remove(group.Id);
        }
    }

    #endregion

    #region Actions - Owners

    /// The placement of a live page in a window that already shows its tab.
    /// The host checks this before reparenting and again before publishing.
    internal MovePage ShownPageHandoff(Guid pageId, Guid sourceWindowId, Guid destinationWindowId) {
        var page = Known(pageId);
        if (page.WindowId != sourceWindowId || page.Phase != PagePhase.Live || page.TabId is not { } tabId
            || device.OnScreen(destinationWindowId) is not { } destination
            || destination.WorkspaceId != page.WorkspaceId || !destination.TabIds.Contains(tabId))
            throw new Rejected(new SelectionChanged());
        return new MovePage(pageId, page.WorkspaceId, destination.SpaceId, tabId, destinationWindowId);
    }

    /// Releases abandoned offers, incomplete moves, and promotions whose
    /// new tab will load the address itself. A stranded page may have popups of its own.
    internal void PruneQuickWindowHandoffs(PageTurn turn) {
        if (!device.Platform.Pages.TracksOfferedWindowHandoffs) return;
        while (open.Values.FirstOrDefault(page => page.WindowHandoff?.IsStranded(this) == true
            || page.QuickWindowPromotionDeadline <= clock.Now) is { } stranded)
            new ReleasePage(stranded.Id, KeepsState: false).Apply(this, turn);
    }

    /// Closes what owns `page`, as the person closing it would. Its tab closes
    /// the way its section closes one (see `CloseTab`), and the window that
    /// hosts the page returns to `returningTo` while its Space holds that tab
    /// and its page is loaded, or else goes back as `CloseTab` does; whatever
    /// shows a Quick Window's or Peek's page closes, keeping nothing of it. A
    /// tab its Space no longer holds and a Space being deleted have nothing
    /// to close, and a locked Space, or the Start Page as its Space's only
    /// tab, keeps its tab.
    internal void CloseOwner(Page page, PageTurn turn, Guid? returningTo = null) {
        if (device.Attached(page.WorkspaceId) is not { } workspace) return;
        if (page.TabId is null) {
            if (!workspace.IsDeleting(page.SpaceId) && workspace.Current.Space(page.SpaceId) is not null)
                turn.Changes.Publish(new TransientPageClosed(page.Id, page.WorkspaceId));
            if (page.HasQuickWindowFrame) new ReleasePage(page.Id, KeepsState: false).Apply(this, turn);
            return;
        }
        if (Tab(page) is not { } tab) return;
        try {
            workspace.Handle(new CloseTab(page.WorkspaceId, page.WindowId, page.SpaceId, tab.Id, returningTo), clock.Now, ids, this);
        } catch (Rejected) {
            // The Space is locked, or its only tab is the Start Page.
        }
    }

    #endregion

    #region Actions - Queries

    /// The live pages the engine can ask before dismissal, in the order of the tabs.
    internal Guid[] DismissiblePagesOfTabs(Guid workspaceId, IReadOnlyList<Guid> tabs) {
        var byTab = open.Values.Where(page => page.WorkspaceId == workspaceId && page.Phase == PagePhase.Live
            && page.Engine.Supports(EngineCapability.BeforeUnload)).ToLookup(page => page.TabId);
        return [.. tabs.SelectMany(tab => byTab[tab]).Select(page => page.Id)];
    }

    /// The live state of the page that shows `tabId` of a workspace in
    /// `windowId`, or in another window of the workspace when that window
    /// hosts none, or null when no page shows the tab.
    public PageLiveState? Showing(Guid workspaceId, Guid windowId, Guid tabId) => PageShowing(workspaceId, windowId, tabId)?.Live;

    /// The hosted page that shows `tabId` of a workspace in `windowId`, or in
    /// another window of the workspace when that window hosts none, or null
    /// when no page shows the tab.
    internal Page? PageShowing(Guid workspaceId, Guid windowId, Guid tabId) {
        Page? elsewhere = null;
        foreach (var page in open.Values) {
            if (page.WorkspaceId != workspaceId || page.TabId != tabId || !page.Phase.HoldsEnginePage) continue;
            if (page.WindowId == windowId) return page;
            elsewhere ??= page;
        }
        return elsewhere;
    }

    /// Releases the page the issuing window put away unless another window
    /// still shows that same engine page through the workspace.
    internal void PutAway(TabPagePutAway putAway, PageTurn turn) {
        var page = PageShowing(putAway.WorkspaceId, putAway.WindowId, putAway.TabId);
        if (page is null) return;
        foreach (var window in device.WindowsShowingTab(putAway.WorkspaceId, putAway.TabId))
            if (window != putAway.WindowId && ReferenceEquals(PageShowing(putAway.WorkspaceId, window, putAway.TabId), page)) return;
        new ReleasePage(page.Id, putAway.KeepsState).Apply(this, turn);
    }

    internal void UnloadTabs(Guid workspaceId, Guid spaceId, IReadOnlySet<Guid> tabIds, PageTurn turn) {
        List<Page>? targets = null;
        foreach (var page in open.Values)
            if (page.WorkspaceId == workspaceId && page.SpaceId == spaceId && page.TabId is { } tabId && tabIds.Contains(tabId))
                (targets ??= []).Add(page);
        if (targets is not null)
            foreach (var page in targets) new ReleasePage(page.Id, KeepsState: true).Apply(this, turn);
    }

    /// Releases pages whose tabs left the sidebar, preserving the history
    /// and engine state of those that can be reopened from the Archive.
    internal void ReleaseDismissedTabs(Guid workspaceId, IReadOnlySet<Guid> tabIds, PageTurn turn) {
        if (!device.Platform.Tabs.ManagesTabPageResidency) return;
        List<Page>? targets = null;
        foreach (var page in open.Values)
            if (page.WorkspaceId == workspaceId && page.TabId is { } tabId && tabIds.Contains(tabId) && Tab(page) is null)
                (targets ??= []).Add(page);
        if (targets is not null)
            foreach (var page in targets)
                new ReleasePage(page.Id, KeepsState: IsArchived(workspaceId, page.SpaceId, page.TabId!.Value)).Apply(this, turn);
    }

    #endregion

    #region Actions - Reports

    /// Brings back each page whose renderer stopped while nobody saw it and
    /// that a window now shows, or shows its failure once the recovery budget
    /// is spent.
    public void RecoverShown(ChangeFeed changes, Action<Engine, EngineCommand> issue) {
        ArgumentNullException.ThrowIfNull(changes);
        ArgumentNullException.ThrowIfNull(issue);
        foreach (var page in open.Values.Where(page => page.RecoversWhenShown && page.Phase == PagePhase.Live && IsShown(page))) {
            var recovers = false;
            Update(page, changes, () => recovers = page.Recover());
            if (recovers) issue(page.Engine, new RecoverPage(page.Id));
        }
    }

    /// Whether a window shows the page: a Quick Window's or Peek's page always,
    /// a hidden page never,
    /// a tab's page when a window over its workspace shows the tab or a split
    /// it belongs to.
    internal bool IsShown(Page page) => page.TabId is { } tabId ? device.Shows(page.WorkspaceId, page.SpaceId, tabId) : !page.IsHidden;

    /// Applies `update` to the page, and publishes the page when that changed
    /// what readers see of it.
    internal void Update(Page page, ChangeFeed changes, Action update) {
        var before = page.State;
        update();
        var after = page.State;
        if (after != before) changes.Publish(new PageChanged(after));
    }

    /// Tells the page's sign-in watch what happened, and publishes the pages
    /// that share it when it moved on. A private page's teaches nothing.
    internal void Watch(Page page, ChangeFeed changes, Action<SignInWatch> tell) {
        if (device.Attached(page.WorkspaceId) is not { IsPrivateBrowsing: false }) return;
        var before = page.SignIn.Stage;
        tell(page.SignIn);
        if (page.SignIn.Stage == before) return;
        foreach (var watched in open.Values.Where(watched => ReferenceEquals(watched.SignIn, page.SignIn)))
            changes.Publish(new PageChanged(watched.State));
    }

    internal bool Enter(Page page, PagePhase next, ChangeFeed changes) {
        if (!page.Enter(next)) return false;
        changes.Publish(new PageChanged(page.State));
        return true;
    }

    /// Applies a page's edit to the session of the workspace it lives in; a
    /// workspace that is gone takes nothing.
    internal void Edit(Page page, PageEdit edit, ChangeFeed changes) {
        if (device.Attached(page.WorkspaceId) is not { } workspace) return;
        foreach (var change in workspace.Apply(edit)) changes.Publish(change);
    }

    #endregion

    #region Actions - Residency

    /// A chat turn or connection keeps all its agent's pages, including popups the agent has
    /// yet to reach. Commands sharing an owner can overlap and finish in either order.
    internal void SetAgentPageResidency(Guid agentId, Guid token, bool held, PageTurn turn) {
        if (held) {
            if (!activeAgents.TryGetValue(agentId, out var holds)) activeAgents[agentId] = holds = [];
            holds.Add(token);
        } else if (activeAgents.TryGetValue(agentId, out var remaining) && remaining.Remove(token) && remaining.Count == 0) {
            activeAgents.Remove(agentId);
            KeepWithinLiveBudget(turn);
        }
    }

    /// Stamps each tab's page with whether a window shows it now, and ends the
    /// Picture in Picture of every page that may not keep one, which `issue`
    /// asks its engine for; see `EndPictureInPicture`.
    public void Stamp(DateTimeOffset now, Action<Engine, EngineCommand> issue) => Stamp(now, issue, changes: null);

    /// At the end of a turn, also forget openers of newly durable tabs here,
    /// so a page moved to another tab is checked even when neither tab changed.
    private void Stamp(DateTimeOffset now, Action<Engine, EngineCommand> issue, ChangeFeed? changes) {
        ArgumentNullException.ThrowIfNull(issue);
        var shown = new Dictionary<Guid, IReadOnlySet<Guid>>();
        foreach (var page in open.Values) {
            var shownAgain = false;
            if (page.TabId is { } tabId) {
                if (!shown.TryGetValue(page.WorkspaceId, out var tabs)) shown[page.WorkspaceId] = tabs = device.OnScreenTabs(page.WorkspaceId);
                shownAgain = page.Seen(tabs.Contains(tabId), now);
                if (changes is not null && page.OpenerTabId is not null
                    && TurnMembership(page.WorkspaceId, page.SpaceId)?.SidebarTabs.GetValueOrDefault(tabId) is { Placement.IsDurable: true })
                    Update(page, changes, page.ForgetOpener);
            }
            EndPictureInPicture(page, shownAgain, issue);
        }
    }

    /// The tab pages the core may unload to give memory back: off screen,
    /// live on an engine that can bring them back,
    /// showing a document, owned by a tab that does not keep its page
    /// loaded, and running no media. An agent's own tabs stay until it is done
    /// with them, since what it did in one is not in the state its engine
    /// brings back. A page that has shown no
    /// document yet stays: nothing of it could come back, and a popup waiting
    /// for its first document would lose the page that opened it. The caller
    /// stamps the pages first.
    internal Page[] ReleasableCandidates(bool underPressure) {
        // Reclaim heavier engines first under pressure. In ordinary browsing
        // keep recent pages warm and use the engine only to break ties.
        TimeSpan? IdleLimit(Page page) => device.Platform.Tabs.IdleUnloadAfter?.Invoke(page.Engine.Kind);
        var eligible = open.Values.Where(CanUnload);
        var ordered = underPressure
            ? eligible.OrderBy(IdleLimit).ThenBy(page => page.HiddenSince)
            : eligible.OrderBy(page => page.HiddenSince).ThenBy(IdleLimit);
        return [.. ordered.ThenBy(page => page.Id)];
    }

    private bool CanUnload(Page page) => MayUnload(page) && page.Live.Url is not null;

    private bool MayUnload(Page page) =>
        page.Phase == PagePhase.Live && page.Engine.Supports(EngineCapability.PageResidency)
        && Tab(page) is { } tab && EligibleForUnload(page.HasResidencyHolds, page.HiddenSince is null,
            page.RunsMedia, tab.KeepsPageLoaded, tab.AgentId is { } owner && activeAgents.ContainsKey(owner));

    // gdp: law Held pages stay: held implies !result
    // gdp: law Visible pages stay: visible implies !result
    // gdp: law Media pages stay: media implies !result
    // gdp: law Kept pages stay: kept implies !result
    // gdp: law Active agents keep their pages: activeAgent implies !result
    // gdp: law Unprotected pages qualify: (!held && !visible && !media && !kept && !activeAgent) implies result
    private static bool EligibleForUnload(bool held, bool visible, bool media, bool kept, bool activeAgent) {
        return !held && !visible && !media && !kept && !activeAgent;
    }

    /// Unloads a tab's page, which closes keeping its state for its tab.
    internal void Unload(Page page, PageTurn turn) {
        Remove(page.Id);
        turn.Changes.Publish(new PageRemoved(page.Id));
        turn.Changes.Publish(new PageUnloaded(page.Id, page.WorkspaceId, page.TabId!.Value));
        Close(page, keepsState: true, turn.Issue);
    }

    /// Expire overdue pages before counting the excess so a shorter engine
    /// deadline never costs another tab its page. Protected pages stay even
    /// past the budget.
    internal void KeepWithinLiveBudget(PageTurn turn) {
        var rules = device.Platform.Tabs;
        if (rules.LivePageBudget is not { } budget) return;
        var now = clock.Now;
        Stamp(now, turn.Issue);
        ExpireIdlePages(now, turn);
        int excess = open.Values.Count(page => page.TabId is not null && page.Phase.HoldsEnginePage) - budget;
        if (excess > 0) {
            foreach (var page in ReleasableCandidates(underPressure: false).Take(excess)) Unload(page, turn);
        }
    }

    /// Use the visibility stamp already taken this turn. Recheck every
    /// protection at expiry, including media that began while off screen.
    private void ExpireIdlePages(DateTimeOffset now, PageTurn turn) {
        if (device.Platform.Tabs.IdleUnloadAfter is not { } idle) return;
        DateTimeOffset? next = null;
        foreach (var page in open.Values) {
            if (page.HiddenSince is not { } hidden) continue;
            var deadline = hidden + idle(page.Engine.Kind);
            if (deadline <= now) {
                if (CanUnload(page)) Unload(page, turn);
            } else if ((next is null || deadline < next) && MayUnload(page)) {
                // A blank page may receive its first document before this deadline.
                next = deadline;
            }
        }
        scheduleIdleExpiry(next);
    }

    /// Asks the page's engine to end the page's Picture in Picture, returning
    /// its video to its place in the page, when a window shows the page again
    /// (`shownAgain`), however the person came back to it and whether the
    /// video left automatically or at their request. It asks whenever this
    /// process may not show the page's Space too: a locked Space, one being
    /// deleted or one that is gone keeps no video on screen, whether a tab, a
    /// Quick Window or a Peek owns the page, so one that floats while its
    /// Space is locked is asked to end each time the core looks.
    internal void EndPictureInPicture(Page page, bool shownAgain, Action<Engine, EngineCommand> issue) {
        if (!page.ShowsPictureInPicture) return;
        if (Shown(page) is null || shownAgain && (device.PersistentPreferences()
            ?? device.Attached(page.WorkspaceId)?.Current.AppPreferences ?? AppPreferences.Default).RedocksVideoOnFocus)
            issue(page.Engine, new ExitPictureInPicture(page.Id));
    }

    /// The tabs of `workspaceId` whose page is loaded in some window: one
    /// that holds its engine's page, which the recent tabs list.
    internal IReadOnlySet<Guid> LoadedTabs(Guid workspaceId) {
        var loaded = new HashSet<Guid>();
        foreach (var page in open.Values)
            if (page.WorkspaceId == workspaceId && page.Phase.HoldsEnginePage && page.TabId is { } tabId) loaded.Add(tabId);
        return loaded;
    }

    /// The tabs of `workspaceId` whose page the window `windowId` shows
    /// without loading one: a loaded page it hosts, or one another of the
    /// workspace's windows hosts where they share their pages.
    internal IReadOnlySet<Guid> LoadedTabs(Guid workspaceId, Guid windowId) {
        var loaded = new HashSet<Guid>();
        foreach (var page in open.Values)
            if (page.WorkspaceId == workspaceId && page.Phase.HoldsEnginePage && page.TabId is { } tabId
                && (page.WindowId == windowId || !GoesWithItsWindow(page))) loaded.Add(tabId);
        return loaded;
    }

    /// The tabs of `workspaceId` whose pages run media, which stay open and
    /// loaded however long nobody looks at them.
    internal IReadOnlySet<Guid> TabsRunningMedia(Guid workspaceId) {
        var media = new HashSet<Guid>();
        foreach (var page in open.Values)
            if (page.WorkspaceId == workspaceId && page.RunsMedia && page.TabId is { } tabId) media.Add(tabId);
        return media;
    }

    /// Refresh each Space once before checking live and retained pages. A
    /// palette load also depends on the window and address. Retained state
    /// only needs a pass after a record or the tabs it follows changed.
    public void FinishTurn(DateTimeOffset now, PageTurn turn) {
        foreach (var key in memberships.Keys) Membership(key.WorkspaceId, key.SpaceId, refreshing: true);
        Stamp(now, turn.Issue, turn.Changes);
        ExpireIdlePages(now, turn);
        if (paletteLoads.Count > 0) PrunePaletteLoads();
        if (!retainedTabsChanged) return;
        retainedSpaces.Clear();
        foreach (var (key, kept) in restoreStates)
            if (RetainingTabs(key.WorkspaceId, kept.SpaceId, key.TabId) is null) Forget(key);
        foreach (var (key, kept) in histories) {
            if (RetainingTabs(key.WorkspaceId, kept.SpaceId, key.TabId) is not { } tabs) ForgetHistory(key);
            else if (kept.OpenerTabId is not null && tabs.SidebarTabs.GetValueOrDefault(key.TabId) is { Placement.IsDurable: true })
                histories[key] = kept with { OpenerTabId = null };
        }
        retainedTabsChanged = false;
    }

    /// Asks the engine to close the page. A tab's page closed keeping its
    /// state hands back what brings it back, which the tab keeps.
    internal void Close(Page page, bool keepsState, Action<Engine, EngineCommand> issue) {
        if (keepsState && page.TabId is { } tabId) {
            if (page.IsAtEngine) keeping[page.Id] = (page.Engine, page.WorkspaceId, page.SpaceId, tabId);
            page.History.Release();
            KeepHistory((page.WorkspaceId, tabId), page);
        }
        if (page.IsAtEngine) issue(page.Engine, new ClosePage(page.Id, keepsState));
    }

    /// The page `pageId` names closed on `engine`, handing back `state`. When
    /// the core asked that engine to close it keeping its state, its tab
    /// keeps what it handed back for the tab's next page.
    internal void KeepRestoreState(Guid pageId, Engine engine, PageRestoreState? state) {
        if (keeping.Remove(pageId, out var kept) && ReferenceEquals(kept.Engine, engine) && state is { } restoreState)
            Keep((kept.WorkspaceId, kept.TabId), kept.SpaceId, engine.Kind, restoreState);
        // A page that left `engine` for another keeps what it handed back for
        // the stretch of its history that engine held.
        if (Hosted(pageId) is { } page && !ReferenceEquals(page.Engine, engine)) page.History.Keep(engine.Kind, state);
        else if (histories.Values.FirstOrDefault(kept => kept.PageId == pageId).History is { } history) history.Keep(engine.Kind, state);
    }

    /// What the tab kept for its next page, taken once, when the tab still
    /// shows the address it kept and the page opens on the engine that kept
    /// it. What it kept for another address or engine is dropped.
    internal PageRestoreState? Restorable(Guid workspaceId, SpaceState space, Guid tabId, EngineKind engine) {
        var key = (workspaceId, tabId);
        if (!restoreStates.TryGetValue(key, out var kept)) return null;
        Forget(key);
        var tab = space.Tabs.FirstOrDefault(tab => tab.Id == tabId);
        return kept.SpaceId == space.Id && kept.Engine == engine && tab?.Url is { } url
            && new WebAddress(url).IsSamePage(new WebAddress(kept.State.Url)) ? kept.State : null;
    }

    /// The history the tab's last page held, taken once, when the tab still
    /// lives in the Space that page did and shows the entry the history
    /// shows. A history for another Space or address is dropped.
    /// Answers whether it came from the tab's archive, whose engine history
    /// the platform restores itself, and the tab that opened the tab.
    internal (PageHistory History, bool Archived, Guid? OpenerTabId)? KeptHistory(Guid workspaceId, SpaceState space, Guid tabId) {
        var key = (workspaceId, tabId);
        if (!histories.TryGetValue(key, out var kept)) return null;
        ForgetHistory(key);
        var tab = space.Tabs.FirstOrDefault(tab => tab.Id == tabId);
        return kept.SpaceId == space.Id && kept.History.Shown is { } shown && tab?.Url is { } url
            && new WebAddress(url).IsSamePage(new WebAddress(shown.Url))
                ? (kept.History, kept.PageId == Guid.Empty, kept.OpenerTabId)
                : null;
    }

    /// The tab `tabId` of `space` takes on `history`, which its archive kept
    /// across a relaunch, for its next page. A tab that has a page, or holds
    /// a history it kept since, keeps that instead.
    internal void KeepArchivedHistory(Guid workspaceId, SpaceState space, Guid tabId, PageHistory history) {
        var key = (workspaceId, tabId);
        if (histories.ContainsKey(key) || open.Values.Any(page => page.WorkspaceId == workspaceId && page.TabId == tabId)) return;
        Remember(key, (space.Id, Guid.Empty, history, OpenerTabId: null));
    }

    /// The history of the page `pageId` names, or of the tab's page it was
    /// until it closed keeping its state, as its tab's archive keeps it. None
    /// for a page of a private workspace, open or closed.
    internal byte[]? ArchivedHistory(Guid pageId) {
        var (workspaceId, history) = Hosted(pageId) is { } page ? (page.WorkspaceId, page.History)
            : histories.FirstOrDefault(kept => kept.Value.PageId == pageId) is { Value.History: { } closed } kept
                ? (kept.Key.WorkspaceId, closed)
                : (Guid.Empty, null);
        return history is not null && device.Attached(workspaceId) is { IsPrivateBrowsing: false } ? history.Archive() : null;
    }

    private void KeepHistory((Guid WorkspaceId, Guid TabId) key, Page page) {
        ForgetHistory(key);
        if (page.History.Shown is not null) Remember(key, (page.SpaceId, page.Id, page.History, page.OpenerTabId));
    }

    private void Remember((Guid WorkspaceId, Guid TabId) key, (Guid SpaceId, Guid PageId, PageHistory History, Guid? OpenerTabId) kept) {
        retainedTabsChanged = true;
        histories[key] = kept;
        historyOrder.Add(key);
        while (historyOrder.Count > MaximumRestoreStates) ForgetHistory(historyOrder[0]);
    }

    private void ForgetHistory((Guid WorkspaceId, Guid TabId) key) {
        if (histories.Remove(key)) retainedTabsChanged = true;
        historyOrder.Remove(key);
    }

    private void Keep((Guid WorkspaceId, Guid TabId) key, Guid spaceId, EngineKind engine, PageRestoreState state) {
        Forget(key);
        retainedTabsChanged = true;
        restoreStates[key] = (spaceId, engine, state);
        restoreOrder.Add(key);
        while (restoreOrder.Count > MaximumRestoreStates) Forget(restoreOrder[0]);
    }

    private void Forget((Guid WorkspaceId, Guid TabId) key) {
        if (restoreStates.Remove(key)) retainedTabsChanged = true;
        restoreOrder.Remove(key);
    }

    /// The tab a page belongs to, as its Space holds it now.
    internal TabState? Tab(Page page) => page.TabId is { } tabId ? Held(page.WorkspaceId, page.SpaceId, tabId) : null;

    /// The Space a page lives in, while its workspace is attached, the Space
    /// is not being deleted and this process may show it; null otherwise.
    internal SpaceState? Shown(Page page) =>
        device.Attached(page.WorkspaceId) is { } workspace && !workspace.IsDeleting(page.SpaceId)
            && workspace.Current.ViewedSpace(page.SpaceId) is { } space && !workspace.IsLocked(space)
            ? space : null;

    /// A tab its Space still holds, in a Space that is not being deleted.
    private TabState? Held(Guid workspaceId, Guid spaceId, Guid tabId) =>
        Membership(workspaceId, spaceId)?.SidebarTabs.GetValueOrDefault(tabId);

    private bool IsArchived(Guid workspaceId, Guid spaceId, Guid tabId) =>
        Membership(workspaceId, spaceId)?.ArchivedIds.Contains(tabId) == true;

    /// Only FinishTurn reads these indexes without rechecking the session.
    private TabMembership? TurnMembership(Guid workspaceId, Guid spaceId) =>
        memberships.GetValueOrDefault((workspaceId, spaceId)) ?? Membership(workspaceId, spaceId);

    private TabMembership? RetainingTabs(Guid workspaceId, Guid spaceId, Guid tabId) {
        var membership = TurnMembership(workspaceId, spaceId);
        if (membership is null || !membership.SidebarTabs.ContainsKey(tabId) && !membership.ArchivedIds.Contains(tabId)) return null;
        retainedSpaces.Add((workspaceId, spaceId));
        return membership;
    }

    /// Session edits replace the lists they change. Check the stored lists
    /// before projecting shared pins, since Viewed makes a fresh list for a
    /// Sub-Space. A borrowed workspace can lose its Space through its source.
    private TabMembership? Membership(Guid workspaceId, Guid spaceId, bool refreshing = false) {
        var key = (workspaceId, spaceId);
        var workspace = device.Attached(workspaceId);
        var session = workspace?.Current;
        if (workspace is null || workspace.IsDeleting(spaceId) || session?.Space(spaceId) is not { } space) {
            if (memberships.Remove(key) && retainedSpaces.Contains(key)) retainedTabsChanged = true;
            return null;
        }
        var ownerTabs = space.PinOwnerId is { } owner ? session.Space(owner)?.Tabs : null;
        var archive = device.Platform.Tabs.ManagesTabPageResidency ? space.ArchivedTabs : null;
        var previous = memberships.GetValueOrDefault(key);
        if (previous is not null && ReferenceEquals(previous.Tabs, space.Tabs) && ReferenceEquals(previous.OwnerTabs, ownerTabs)
            && ReferenceEquals(previous.Archive, archive)) return previous;

        // An index used only for a live page need not follow later edits.
        if (refreshing && !retainedSpaces.Contains(key)) {
            memberships.Remove(key);
            return null;
        }

        var visible = session.Viewed(space).Tabs.ToDictionary(tab => tab.Id);
        var archived = previous is not null && ReferenceEquals(previous.Archive, archive)
            ? previous.ArchivedIds : archive?.Select(entry => entry.Tab.Id).ToHashSet() ?? [];
        if (previous is not null && retainedSpaces.Contains(key)
            && (previous.SidebarTabs.Count != visible.Count || !previous.ArchivedIds.SetEquals(archived)
                || visible.Values.Any(tab => !previous.SidebarTabs.TryGetValue(tab.Id, out var old)
                    || old.Placement.IsDurable != tab.Placement.IsDurable))) retainedTabsChanged = true;
        return memberships[key] = new(space.Tabs, ownerTabs, archive, visible, archived);
    }

    #endregion

    #region Actions - Tab groups

    /// The tab group `groupId` names while the core follows it, or null.
    internal PageGroup? Group(Guid groupId) => groups.GetValueOrDefault(groupId);

    /// The core follows `group` from now on.
    internal void Follow(PageGroup group) => groups[group.Id] = group;

    /// Asks the engines for what the folders that show their tab groups hold
    /// now, which `issue` hands them, stops following a group whose folder or
    /// Space went, and has the device store keep the persistent session's; see
    /// `PageGroup.Reconcile`.
    public void ReconcileGroups(Action<Engine, EngineCommand> issue) {
        ArgumentNullException.ThrowIfNull(issue);
        foreach (var group in groups.Values.ToArray())
            if (!group.Reconcile(this, issue)) groups.Remove(group.Id);
        device.KeepTabGroups([.. groups.Values.Select(group => group.Record()).OfType<TabGroupRecord>()]);
    }

    #endregion

    #region Actions - Rules

    /// The page `pageId` names while the core hosts it, or null.
    public Page? Hosted(Guid pageId) => open.GetValueOrDefault(pageId);

    /// Whether the core hosts the page `pageId` names.
    internal bool IsOpen(Guid pageId) => open.ContainsKey(pageId);

    /// Whether `page` goes when the window that hosts it closes. The windows
    /// over one workspace share its pages only where both the device and the
    /// workspace's kind let them; a page they share stays for the workspace's
    /// other windows, or its next.
    internal bool GoesWithItsWindow(Page page) => device.Attached(page.WorkspaceId) is not { } workspace
        || !(device.Platform.SharesPagesAcrossWindows && workspace.Kind.SharesPagesAcrossWindows);

    /// The core hosts `page` from now on.
    internal void Add(Page page) {
        page.PublishesSiteControlDocument = device.Platform.PublishesSiteControlDocuments;
        open[page.Id] = page;
    }

    /// The core no longer hosts the page `pageId` names, which it answers, or
    /// null when it hosted no such page.
    internal Page? Remove(Guid pageId) => open.Remove(pageId, out var page) ? page : null;

    /// The page `pageId` names, refused with `UnknownPage` when the core does
    /// not host it.
    internal Page Known(Guid pageId) => open.TryGetValue(pageId, out var page) ? page : throw new Rejected(new UnknownPage(pageId));

    /// The Quick Window or Peek page `pageId` names, as it is or as it was
    /// when its owner unloaded it, or null when this device hosts no such page
    /// and remembers none. An unloaded page cannot move to a tab's window, and
    /// one of a workspace that closed is not remembered.
    public TransientPage? Transient(Guid pageId) => open.TryGetValue(pageId, out var page)
        ? page.TabId is null ? Transient(page) : null
        : unloaded.GetValueOrDefault(pageId);

    /// Whether the core remembers what the Quick Window or Peek page `pageId`
    /// names showed when its owner unloaded it.
    internal bool RemembersUnloaded(Guid pageId) => unloaded.ContainsKey(pageId);

    /// Remembers what a Quick Window or Peek page showed when its owner
    /// unloaded it.
    internal void RememberUnloaded(TransientPage page) => unloaded[page.Id] = page;

    /// Forgets an unloaded Quick Window or Peek page the session kept or
    /// archived, or its owner released for good.
    public void ForgetUnloaded(Guid pageId) => unloaded.Remove(pageId);

    /// What a Quick Window's or Peek's page shows, as its window keeps or
    /// archives it.
    internal TransientPage Transient(Page page) => new(page.Id, page.WorkspaceId, page.SpaceId, page.ProfileId,
        !page.IsStandaloneQuickWindow && page.Engine.Supports(EngineCapability.WorkspaceTransfer), page.Live.Address, page.Live.Title);

    /// The Space a page may live in: one the workspace holds, that is not
    /// being deleted, here or in the workspace a borrowed one borrows from, and
    /// that this process may show.
    internal SpaceState Hosting(NativeSessionAuthority workspace, Guid spaceId) {
        var session = workspace.Current;
        var space = session.KnownSpace(spaceId);
        if (workspace.IsDeleting(spaceId)) throw new Rejected(new SpaceBeingDeleted(spaceId));
        if (workspace.IsLocked(space)) throw new Rejected(new SpaceLocked(spaceId));
        return session.Viewed(space);
    }

    /// The Space `page` browses in, as `Hosting` reads it, which keeps the
    /// page's profile. Refused like `Hosting`, and when the Space keeps
    /// another profile.
    internal SpaceState Browsing(Page page) {
        var space = Hosting(device.Workspace(page.WorkspaceId), page.SpaceId);
        return space.ProfileId == page.ProfileId ? space : throw new Rejected(new PageProfileMismatch(page.Id, space.Id));
    }

    /// A window hosts one page for a tab at a time. Whether the workspace holds
    /// the tab is not checked yet: selection can present a tab before the
    /// core's session has it, and an `UnknownTab` rejection arrives with the
    /// session intents.
    internal void RequireUnowned(Guid workspaceId, Guid windowId, Guid? tabId, Page? moving) {
        if (tabId is not { } tab) return;
        if (PageForTab(workspaceId, windowId, tab) is { } owner && owner != moving)
            throw new Rejected(new TabAlreadyHasPage(tab, owner.Id));
    }

    /// The page this window owns for the tab, including a failed view the card can retry.
    internal Page? PageForTab(Guid workspaceId, Guid windowId, Guid tabId) {
        foreach (var page in open.Values)
            if (page.WorkspaceId == workspaceId && page.WindowId == windowId && page.TabId == tabId) return page;
        return null;
    }

    /// A transient page the tab has kept, while its native surface travels to the window.
    internal bool AwaitsPromotedPage(Guid workspaceId, Guid windowId, Guid tabId) {
        foreach (var page in open.Values)
            if (page.WorkspaceId == workspaceId && page.PromotionDestination == (windowId, tabId)) return true;
        return false;
    }

    #endregion
}

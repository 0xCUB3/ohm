using OhmKernel.Contracts;
using OhmKernel.Domain;

namespace OhmKernel.Application;

/// One page this device hosts: its owner, the window that hosts it, the engine
/// that hosts it, where it stands there and its live state. Its engine page
/// lives in the profile of the Space it opened in, so the page only ever moves
/// between Spaces of that profile. It may move to another engine, which
/// creates it anew in that profile.
internal sealed class Page {
    #region Types

    internal enum LinkOpening { None, Offered, Committed, Expired, Detached }

    #endregion

    #region Static Variables

    /// How long after its document is recorded the page's visit still takes
    /// the titles the page gives itself, and how many. A page that names
    /// itself as it settles names its visit; one that later flashes news in
    /// its title, such as unread mail, leaves history alone. Its tab follows
    /// every title.
    public static readonly TimeSpan HistoryTitleWindow = TimeSpan.FromSeconds(5);
    public const int HistoryTitleChanges = 5;

    /// How many loads pages have been asked for, which orders them.
    private static long loads;

    #endregion

    #region Variables

    private readonly HashSet<Guid> residencyHolds = [];
    internal bool HasResidencyHolds => residencyHolds.Count != 0;

    public Guid Id { get; }
    public Engine Engine { get; private set; }
    public Guid ProfileId { get; }

    public Guid WorkspaceId { get; private set; }
    public Guid SpaceId { get; private set; }

    /// The tab that owns the page, or null for a transient request's page: a
    /// Quick Window's, a Peek's, or one of its engine's own pages in Settings.
    public Guid? TabId { get; private set; }

    /// The window that hosts the page. A window that shares its pages with
    /// others shows this page without owning it.
    public Guid WindowId { get; private set; }

    /// How the page presents while it has no tab, as it opened.
    public TransientPresentation? Transient { get; }

    /// Whether the page is an agent's hidden copy, which no window shows.
    internal bool IsHidden => TabId is null && Transient is { IsSeen: false };

    /// The desktop shell's handoff for this page, while the Quick Window
    /// owns it or is waiting for it. Shared read models handle adoption directly.
    internal OfferedWindowHandoff? WindowHandoff { get; set; }
    internal Guid? QuickWindowFrameId { get; set; }
    internal DateTimeOffset? QuickWindowPromotionDeadline { get; set; }
    /// The tab waiting to take this live page after its engine surface moves.
    internal (Guid WindowId, Guid TabId)? PromotionDestination { get; set; }
    internal bool HasQuickWindowFrame => WindowHandoff is not null || QuickWindowFrameId is not null;
    internal bool IsStandaloneQuickWindow => QuickWindowFrameId == WindowId;
    internal Guid NativeWindowId => QuickWindowFrameId ?? WindowId;

    /// Whether another page opened this one: a script's window, a link to a
    /// new tab or window, a link the person followed into a new tab, Peek or
    /// split, or an extension's tab or window, whose opener is the extension.
    /// Such a page may close itself.
    public bool OpenedByPage { get; }

    /// Whether the page stays on its opener's engine wherever it goes, since a
    /// move would cut the tie between their documents, as it would a sign-in
    /// window's `window.opener`. The site's engine choice moves it only when
    /// the person asks for an address in it. A page that opened from a link
    /// has no such tie and follows each site's choice.
    public bool StaysWithOpener { get; private set; }

    /// An offered tab can confirm that it has no opener before or just after
    /// its first document commits. Only a detached link uses the default
    /// engine as a fallback, and only through its opening redirects.
    internal LinkOpening OpeningLink { get; private set; }

    /// The tab that opened this page's tab, while that tab is an open tab: a
    /// link followed into a new tab or split, from a page or from a chat in
    /// Ask, or a page's own new tab.
    /// Going back from the page's first entry closes its tab and shows that
    /// one. A tab the person opened, or one saved or pinned since, has none,
    /// and neither does a page brought back across a relaunch: the link is
    /// never saved or synced.
    public Guid? OpenerTabId { get; private set; }

    public PagePhase Phase { get; private set; } = PagePhase.Opening;

    public PageState State {
        get {
            var live = Live;
            var siteControl = PublishesSiteControlDocument ? new SiteControlDocument(
                WindowId: WindowId, Revision: SiteControlRevision, Origin: SiteControlOrigin,
                WithoutCertificate: SiteConnection(security: live.Security, origin: SiteControlOrigin, hasCertificate: false),
                WithCertificate: SiteConnection(security: live.Security, origin: SiteControlOrigin, hasCertificate: true),
                IsErrorPage: SiteControlShowsError, ListingExtensionId: SiteControlListingExtensionId)
                : null;
            return new(Id, WorkspaceId, SpaceId, TabId, Engine.Kind, Phase, live, SiteControlDocument: siteControl, WindowId: WindowId,
                SignIn: SignIn.Stage);
        }
    }

    /// What rules and views read of the page now: what its engine last showed,
    /// how secure its document's connection is, judged from what the engine
    /// knows of it, whether it can go back or forward, and why its latest
    /// navigation failed. A failure over the document the page still shows
    /// can be left for that document, and a tab another tab opened closes
    /// back to it, so the page can go back even when its history cannot.
    public PageLiveState Live => new(shown.Url, shown.PendingUrl, shown.Title, shown.IsLoading,
        History.CanGoBack || failure is { ReplacedDocument: false } && shown.Url is not null || OpenerTabId is not null,
        History.CanGoForward,
        PageSecurity.Judging(shown.Security, shown.Url), failure, shown.Media) { DisplayedAddress = displayedAddress };

    /// What learns how the person signs in to the page's site with an account
    /// they have elsewhere, shared with the page that opened this one to.
    public SignInWatch SignIn { get; }

    /// The page's back and forward history across the engines it moved
    /// through, as their reports and the page's moves left it.
    public PageHistory History { get; private set; } = new();

    /// The icon the engine last reported for the document the page shows.
    public PageIcon? Icon { get; private set; }

    /// The requests the content filter stopped of the document the page
    /// shows, by registrable domain.
    private readonly Dictionary<string, int> blocked = [];

    /// What the content filter stopped of the document the page shows.
    public PageBlocking Blocking {
        get {
            if (blocked.Count == 0) return PageBlocking.None;
            int total = 0;
            var trackers = new BlockedTracker[blocked.Count];
            int index = 0;
            foreach (var (domain, count) in blocked) {
                total += count;
                trackers[index++] = new BlockedTracker(domain, count);
            }
            Array.Sort(trackers, static (a, b) => b.Requests != a.Requests
                ? b.Requests.CompareTo(a.Requests) : string.CompareOrdinal(a.Domain, b.Domain));
            return new(total, trackers);
        }
    }

    /// What the page's engine last reported it shows, with the address the
    /// core asked it to load since.
    private PageSnapshot shown = PageSnapshot.Blank;

    /// What each state the page makes read last for the address it shows, so
    /// a title, load or media change parses no address again.
    private readonly DisplayedAddress displayedAddress = new();

    /// Why the page's latest navigation failed, until another commits a new
    /// document or the page is asked to load or leave the failure.
    private PageFailure? failure;

    /// When the page was last asked to load, among every page's loads.
    private long loadedAt;

    /// The https address Ohm chose for a site the person typed without a
    /// scheme, which the page's latest load heads to, with the http address
    /// that loads instead when https can't reach it. Another load, a new
    /// document or a failure forgets it.
    private (Uri Https, string Http)? httpFallback;

    /// The address of the page the document shows, as it last committed or
    /// was recorded.
    private string? documentUrl;
    private SiteOrigin? documentOrigin;

    /// The extension named by the last committed address, including same-document moves.
    private string? siteControlListingExtensionId;

    /// The Windows panel's identity includes failures that replaced the document.
    private long siteControlRevision;

    /// Whether the current document has committed but its engine has yet to report a snapshot.
    private bool awaitsSiteControlSnapshot;

    /// Whether the committed page is a replacement error document for Site Controls.
    internal bool SiteControlShowsError { get; private set; }

    /// The Windows action fence advances independently of the browsing document count.
    internal long SiteControlRevision => PublishesSiteControlDocument ? siteControlRevision : Documents;

    /// An error document never inherits the previous site's address or authority.
    internal string? SiteControlAddress => SiteControlShowsError ? null : DocumentAddress;

    /// The current listing ID both the offer and the platform's pre-dispatch check read.
    internal string? SiteControlListingExtensionId => SiteControlAddress is { } address
        ? PublishesSiteControlDocument ? siteControlListingExtensionId : new StoreListingExtension(Address: address).Recognize()
        : null;

    /// The origin of the document the panel can act on.
    internal SiteOrigin? SiteControlOrigin => SiteControlAddress is { } address
        ? PublishesSiteControlDocument ? documentOrigin : new WebAddress(address).Origin
        : null;

    internal bool HasSecureCommittedConnection => CommittedSecurity(Live.Security, SiteControlOrigin)?.IsSecure == true;

    /// Waits for the error page's own title instead of borrowing the previous one.
    internal string SiteControlTitle => SiteControlShowsError && !shown.Security.ErrorPage ? "" : shown.Title;

    /// Whether the platform consumes the live document and origin as an action fence.
    internal bool PublishesSiteControlDocument { get; set; }

    /// The address of the page the document shows, or null before one
    /// committed.
    public string? DocumentAddress {
        get => documentUrl;
        private set {
            if (documentUrl == value) return;
            documentUrl = value;
            if (PublishesSiteControlDocument) {
                documentOrigin = value is null ? null : new WebAddress(value).Origin;
                siteControlListingExtensionId = value is null ? null : new StoreListingExtension(Address: value).Recognize();
            }
        }
    }

    /// Whether the page has loaded nothing yet: its engine is still creating
    /// it, or created it and it neither shows a document nor heads to one.
    public bool AwaitsFirstLoad => Phase == PagePhase.Opening
        || Phase == PagePhase.Live && documentUrl is null && shown.Url is null && shown.PendingUrl is null;

    /// The document's navigation is recorded, or ended with nothing to record.
    private bool isRecorded;

    /// The document's record, while its title follows the page's: the title
    /// it last gave the tab and history, empty when the page had none, when
    /// it was recorded, and how often its visit took a later title.
    private (string Title, DateTimeOffset At, int VisitTitles)? record;

    /// How many documents the page has shown, so a question it answered can
    /// tell whether that document is still the one it shows.
    public long Documents { get; private set; }

    /// When the page left the screen, or null while a window shows it.
    public DateTimeOffset? HiddenSince { get; private set; }

    /// Whether the page's engine last said a video of the page floats in
    /// Picture in Picture, or is about to.
    public bool ShowsPictureInPicture => Phase == PagePhase.Live && shown.Media.HasFlag(PageMediaActivity.PictureInPicture);

    /// Whether the page runs media its engine last reported: playing or
    /// audible, capturing a camera, microphone or screen, or holding a
    /// Picture in Picture window, playing or paused. Such a page stays loaded
    /// whatever memory pressure or cleanup would otherwise take.
    public bool RunsMedia => Phase == PagePhase.Live && shown.Media != PageMediaActivity.None;

    /// How many times in a row the page's renderer stopped where a window
    /// showed it, or came back once shown, since a document last finished
    /// loading or the person asked for one.
    private int crashes;

    /// Why the page's renderer stopped while nobody could see it, until a
    /// window shows the page and the core brings it back.
    private (string Domain, long Code)? stoppedUnseen;

    /// The page's renderer stopped while nobody could see it, and the core
    /// brings it back once a window shows it.
    public bool RecoversWhenShown => stoppedUnseen is not null;

    /// The address a page that moved to another engine loads once that
    /// engine has created it, and the history entry the load stands for when
    /// the page returned to one.
    private string? rehostedAddress;
    private Guid? rehostedEntry;

    /// The page moved to an engine that is yet to be asked to create it, and
    /// what of its history that engine restores.
    public bool AwaitsCreation { get; private set; }
    private PageRestoreState? awaitedRestore;

    /// Its engine holds the page, or is making it, so closing it closes that.
    public bool IsAtEngine => Phase.HoldsEnginePage && !AwaitsCreation;

    /// The site the page stays on its engine for, whatever engine the site is
    /// chosen for: the one the person moved it there on. Another site's own
    /// choice still moves the page.
    private SiteOrigin? keptSite;

    /// Whether a redirect of the page's navigation may still move it to the
    /// engine chosen for the site it reaches, until the navigation ends.
    private enum RedirectCourse {
        /// It may.
        Open,
        /// It may, and the page was asked to load an address, so the
        /// navigation that starts next is new, even to an entry it holds.
        Asked,
        /// The navigation goes back or forward, and a move would drop the
        /// entries ahead.
        Retracing,
        /// A redirect moved the page already. Two sites that redirect to each
        /// other from different engines would move it forever.
        Crossed
    }
    private RedirectCourse course;

    /// Why the page moved to another engine, each reason once.
    private readonly HashSet<RehostReason> movedFor = [];

    /// The document that already handled a protected-media capability probe,
    /// either by preparing an engine fallback or by reporting it unplayable.
    private long? protectedMediaAttempt;

    /// What the person answered the document `heldFor` names, in the Space it
    /// names, without asking Ohm to remember it. Never saved or published.
    private readonly Dictionary<PermissionQuestion, bool> heldAnswers = [];
    private (long Document, Guid SpaceId) heldFor;



    #endregion

    #region Constructors

    public Page(Guid id, Engine engine, Guid profileId, Guid workspaceId, Guid spaceId, Guid? tabId, Guid windowId,
        TransientPresentation? transient, bool openedByPage = false, Guid? openerTabId = null, SignInWatch? signIn = null,
        bool offeredLink = false) {
        Id = id;
        Engine = engine;
        ProfileId = profileId;
        WorkspaceId = workspaceId;
        SpaceId = spaceId;
        TabId = tabId;
        WindowId = windowId;
        Transient = transient;
        OpenedByPage = StaysWithOpener = openedByPage;
        OpenerTabId = openerTabId;
        if (offeredLink) OpeningLink = LinkOpening.Offered;
        SignIn = signIn is { Stage: not SignInStage.None } ? signIn : new(id);
    }

    #endregion

    #region Actions - Lifecycle

    internal void AcquireResidency(Guid token) => residencyHolds.Add(token);

    /// Only the last consumer leaving makes the page eligible again.
    internal bool ReleaseResidency(Guid token) => residencyHolds.Remove(token) && !HasResidencyHolds;

    /// Moves the page to `next` when it may follow the phase the page is in,
    /// and answers whether it did.
    public bool Enter(PagePhase next) {
        if (!next.Follows(Phase)) return false;
        Phase = next;
        return true;
    }

    /// Gives the page a new owner in a Space of its profile, hosted by `windowId`.
    public void Move(Guid workspaceId, Guid spaceId, Guid? tabId, Guid windowId) {
        WorkspaceId = workspaceId;
        SpaceId = spaceId;
        TabId = tabId;
        WindowId = windowId;
    }

    /// A link opened the page, so nothing ties it to its opener's engine.
    public void LeaveOpenersEngine() {
        StaysWithOpener = false;
        if (OpenedByPage && TabId is not null) OpeningLink = LinkOpening.Detached;
    }

    /// An outstanding opener check can still free the tab to follow later
    /// website rules, but it can no longer move the current navigation.
    public void EndOpeningLink() => OpeningLink = StaysWithOpener && OpeningLink != LinkOpening.None
        ? LinkOpening.Expired : LinkOpening.None;

    /// The page moves to `engine` for `reason`, and `engine` opens it anew and
    /// loads `address` once it has created it. Nothing the old engine showed
    /// stays but the page's history, and the page shows itself heading to
    /// `address` at once.
    public void Rehost(Engine engine, string? address, RehostReason reason) {
        if (reason.KeepsSite) EndOpeningLink();
        movedFor.Add(reason);
        History.Leave(engine.Kind, address);
        Arrive(engine, address, load: address, entry: null);
    }

    /// A navigation to another document started at `url`. One that starts on
    /// the engine a redirect moved the page to goes on with that redirect.
    public void Start(string url) {
        if (OpeningLink == LinkOpening.Committed) EndOpeningLink();
        if (course == RedirectCourse.Asked ? History.Replays(url) : History.Retraces(url)) course = RedirectCourse.Retracing;
        else if (course != RedirectCourse.Crossed) course = RedirectCourse.Open;
    }

    /// Whether a redirect may move the page to another engine.
    public bool FollowsRedirects => course is RedirectCourse.Open or RedirectCourse.Asked;

    /// A redirect moved the page to the engine it is on now.
    public void Cross() => course = RedirectCourse.Crossed;

    /// Whether a redirect moved the page during the navigation under way.
    public bool Crossed => course == RedirectCourse.Crossed;

    /// The page goes back or forward to a history entry another engine held,
    /// and `engine` opens it anew, heading to `address`: restoring the
    /// history it kept, or loading `entry` afresh once it created the page.
    /// A return is no move of the page's own, so it records no reason.
    public void Return(Engine engine, string address, Guid? entry) =>
        Arrive(engine, address, load: entry is null ? null : address, entry);

    /// The page's new engine creates it later, restoring `restore`.
    public void AwaitCreation(PageRestoreState? restore) => (AwaitsCreation, awaitedRestore) = (true, restore);

    /// What the page's engine restores as it creates the page now, taken once.
    public PageRestoreState? TakeCreation() {
        var restore = awaitedRestore;
        (AwaitsCreation, awaitedRestore) = (false, null);
        return restore;
    }

    /// The page loads `url` once its engine has created it, in place of what it
    /// moved there for.
    public void LoadOnceCreated(string url) => (rehostedAddress, rehostedEntry, awaitedRestore) = (url, null, null);

    /// The page stays on its engine while it stays on `site`.
    public void KeepEngine(SiteOrigin? site) => keptSite = site;

    /// Whether the page stays on its engine at `url`, a page of the site it
    /// keeps the engine for.
    public bool KeepsEngine(string url) => keptSite is not null && new WebAddress(url).Origin == keptSite;

    /// Opens the failed view again on the same engine, retaining its owner.
    public void RetryCreation(string? address) {
        var site = keptSite;
        Arrive(Engine, address, load: address, entry: null);
        KeepEngine(site);
    }

    /// The page opens anew on `engine`, heading to `address`, and loads
    /// `load` once created, as `entry` when it names one.
    private void Arrive(Engine engine, string? address, string? load, Guid? entry) {
        Documents++;
        Engine = engine;
        Phase = PagePhase.Opening;
        keptSite = null;
        course = RedirectCourse.Open;
        rehostedAddress = load;
        rehostedEntry = entry;
        shown = PageSnapshot.Blank with { PendingUrl = address };
        failure = null;
        DocumentAddress = null;
        SiteControlShowsError = false;
        isRecorded = false;
        record = null;
        Icon = null;
        crashes = 0;
        stoppedUnseen = null;
    }

    /// Records the current document's protected-media probe once per document,
    /// so repeated capability probes never repeat a canceled before-unload
    /// prompt or an unplayable-media notice.
    public bool TryProtectedMediaAttempt() {
        if (protectedMediaAttempt == Documents) return false;
        protectedMediaAttempt = Documents;
        return true;
    }

    /// The person answered `question` for the document the page shows, which
    /// holds for that document alone while the page stays in its Space.
    internal void Hold(PermissionQuestion question, bool grants) {
        if (heldFor != (Documents, SpaceId)) heldAnswers.Clear();
        heldFor = (Documents, SpaceId);
        heldAnswers[question] = grants;
    }

    /// What the person answered the document the page shows when it asked
    /// `question` before, or null when they have not.
    internal bool? Held(PermissionQuestion question) =>
        heldFor == (Documents, SpaceId) && heldAnswers.TryGetValue(question, out var grants) ? grants : null;

    /// Lets go of each answer the page holds that `ends` says no longer does.
    internal void ReleaseHeld(Func<PermissionQuestion, bool> ends) {
        List<PermissionQuestion>? expired = null;
        foreach (var question in heldAnswers.Keys)
            if (ends(question)) (expired ??= []).Add(question);
        if (expired is not null)
            foreach (var question in expired) heldAnswers.Remove(question);
    }

    /// Whether the page ever moved to another engine for `reason`.
    public bool MovedFor(RehostReason reason) => movedFor.Contains(reason);

    /// The load the page makes now that its new engine created it, taken
    /// once: its address and the history entry it stands for, if any; null
    /// for a page that did not move, or one whose engine restores history.
    public LoadPage? TakeRehostedLoad() {
        if (rehostedAddress is not { } address) return null;
        var load = new LoadPage(Id, address, rehostedEntry);
        rehostedAddress = null;
        rehostedEntry = null;
        return load;
    }

    #endregion

    #region Actions - Navigation

    /// Gives Site Controls the snapshot's security only when it describes the committed document and origin.
    internal SiteConnectionReading SiteConnection(PageSecurity security, SiteOrigin? origin, bool hasCertificate) =>
        SiteConnectionReading.Classify(CommittedSecurity(security, origin), origin, hasCertificate);

    private PageSecurity? CommittedSecurity(PageSecurity security, SiteOrigin? origin) {
        if (awaitsSiteControlSnapshot || SiteControlShowsError) return null;
        bool snapshotDescribesOrigin = shown.Url == DocumentAddress
            || (shown.Url is { } address ? new WebAddress(address).Origin : null) == origin;
        return snapshotDescribesOrigin ? security : null;
    }

    /// A navigation took effect at `url`. A new document begins a record of
    /// its own, without the icon of the one it replaced. A move within the
    /// document begins one only when it reaches another page: a fragment is
    /// part of the page it names, and the document keeps its icon.
    public void Commit(string url, bool sameDocument) {
        if (!sameDocument) {
            if (OpeningLink != LinkOpening.None && url != AddressResolution.AboutBlank
                && !url.StartsWith(AddressResolution.AboutBlank + "#", StringComparison.Ordinal)) {
                if (OpeningLink == LinkOpening.Offered) OpeningLink = LinkOpening.Committed;
                else EndOpeningLink();
            }
            // Reaching another page renews the crash budget. Finishing a load does
            // not, or a page that stops after every reload would reload forever.
            if (DocumentAddress is { } previous && !new WebAddress(previous).IsSamePage(new WebAddress(url))) crashes = 0;
            failure = null;
            httpFallback = null;
            stoppedUnseen = null;
            course = RedirectCourse.Open;
            Documents++;
            if (PublishesSiteControlDocument) {
                siteControlRevision++;
                SiteControlShowsError = false;
                awaitsSiteControlSnapshot = true;
            }
        }
        if (sameDocument && documentUrl is { } shown && new WebAddress(shown).IsSamePage(new WebAddress(url))) return;
        DocumentAddress = url;
        isRecorded = false;
        record = null;
        if (!sameDocument) Icon = null;
    }

    /// Counts the requests the content filter stopped of the page's document,
    /// by domain, from nothing for a new document. Answers whether the count
    /// changed.
    public bool Block(bool startsDocument, IReadOnlyDictionary<string, int> requests) {
        bool changes = requests.Count > 0 || startsDocument && blocked.Count > 0;
        if (startsDocument) blocked.Clear();
        foreach (var (domain, count) in requests) blocked[domain] = blocked.GetValueOrDefault(domain) + count;
        return changes;
    }

    /// A navigation finished at `url`, titled `title`, at `now`. Answers
    /// whether it is the first finish of its document, which the core
    /// records; a later one records nothing.
    public bool Finish(string url, string title, DateTimeOffset now) {
        if (isRecorded) return false;
        DocumentAddress = url;
        isRecorded = true;
        record = (title, now, 0);
        return true;
    }

    /// The title the page gave its recorded document since, which its tab
    /// and, while `HistoryTitleWindow` and `HistoryTitleChanges` allow, its
    /// visit take at `now`: the address of the record, the title, and whether
    /// the visit takes it. A visit recorded without a title takes the first
    /// one the page gives whenever it comes, as a page loaded out of sight
    /// names itself only once it is shown. Null while the page shows no title,
    /// the one recorded, or another page than the one recorded.
    public (string Url, string Title, bool Visit)? Retitle(DateTimeOffset now) {
        if (record is not var (recorded, at, visitTitles) || documentUrl is not { } url || string.IsNullOrEmpty(shown.Title)
            || shown.Title == recorded || shown.Url is not { } address || !new WebAddress(address).IsSamePage(new WebAddress(url)))
            return null;
        var visit = recorded.Length == 0 || now - at <= HistoryTitleWindow && visitTitles < HistoryTitleChanges;
        record = (shown.Title, at, visit ? visitTitles + 1 : visitTitles);
        return (url, shown.Title, visit);
    }

    /// A navigation failed as `reason` describes, so the document it was
    /// loading records nothing, and the page shows the failure in place of
    /// where it was heading.
    public void Fail(PageFailure reason) {
        isRecorded = true;
        record = null;
        failure = reason;
        httpFallback = null;
        course = RedirectCourse.Open;
        shown = shown with { PendingUrl = null };
    }

    /// Invalidates Windows Site Controls when an error replaces its document.
    internal void NoteSiteControlFailure(PageFailure reason) {
        if (!PublishesSiteControlDocument || !reason.ReplacedDocument) return;
        siteControlRevision++;
        SiteControlShowsError = true;
    }

    /// The page is asked to load `url`, and shows it heading there at once.
    /// A load the person asks for starts crash recovery over.
    public void Load(string url) {
        failure = null;
        httpFallback = null;
        crashes = 0;
        stoppedUnseen = null;
        course = RedirectCourse.Asked;
        loadedAt = Interlocked.Increment(ref loads);
        shown = shown with { PendingUrl = url };
    }

    /// The load the page heads to now, of what the person typed as `typed`,
    /// falls back to http when https can't reach it, when `typed` names a
    /// site without a scheme and the page heads to its https address.
    public void FallBackToHttp(AddressResolution typed) {
        ArgumentNullException.ThrowIfNull(typed);
        if (typed.HttpFallback is { } http && Uri.TryCreate(typed.Url, UriKind.Absolute, out var https) && IsHeadingTo(https))
            httpFallback = (https, http);
    }

    /// Whether the page's latest load heads to `address`.
    public bool IsHeadingTo(Uri address) =>
        Uri.TryCreate(shown.PendingUrl, UriKind.Absolute, out var pending) && pending == address;

    /// When the page was last asked to load, later loads ordering after
    /// earlier ones across every page.
    public long LoadedAt => loadedAt;

    /// The http address to load instead of the navigation that failed as
    /// `reported`: the one the page's typed https load falls back to, when
    /// https couldn't reach that address. Taken once; null for any other
    /// failure, which forgets it too.
    public string? TakeHttpFallback(PageFailure reported) {
        ArgumentNullException.ThrowIfNull(reported);
        var fallback = httpFallback;
        httpFallback = null;
        return fallback is var (https, http) && reported.Error.FallsBackToHttp
            && Uri.TryCreate(reported.Url, UriKind.Absolute, out var failed) && failed == https ? http : null;
    }

    /// The load the page was heading to will not happen, so it shows the
    /// document it had.
    public void CancelLoad() => shown = shown with { PendingUrl = null, IsLoading = false };

    /// The person left the page's failure for the document behind it.
    public void LeaveFailure() => failure = null;

    /// The page's tab was saved or pinned, which closes as its section keeps
    /// it, so going back from its first entry no longer closes it.
    public void ForgetOpener() => OpenerTabId = null;

    /// The page restores what an earlier page of its tab showed at `url`, and
    /// shows it heading there at once, so its owner does not load it anew.
    public void Restoring(string url) => shown = shown with { PendingUrl = url };

    /// The page takes on the history its tab's last page held, restoring
    /// that page's engine's history when `restores`.
    public void Resume(PageHistory history, bool restores) {
        History = history;
        history.Reopen(Engine.Kind, restores);
    }

    /// Whether a window shows the page now. A page leaving the screen is
    /// stamped at `now`; one already off screen keeps its stamp. Answers
    /// whether the page came back on screen, which a page ending a video's
    /// Picture in Picture reads.
    public bool Seen(bool isShown, DateTimeOffset now) {
        var returned = isShown && HiddenSince is not null;
        HiddenSince = isShown ? null : HiddenSince ?? now;
        return returned;
    }

    /// The engine reported what the page shows now.
    public void Show(PageSnapshot snapshot) {
        shown = snapshot;
        // The binding delivers snapshots and commits in order.
        awaitsSiteControlSnapshot = false;
    }

    /// The engine reported an icon for the document. Answers whether its tab
    /// may wear it now: the page has a tab and the document is recorded, so
    /// the tab shows it. Otherwise the record adopts it.
    public bool ShowIcon(PageIcon icon) {
        Icon = icon;
        return TabId is not null && isRecorded;
    }

    #endregion

    #region Actions - Crashes

    /// The page's renderer stopped, for the engine's reason `domain` and
    /// `code`. Answers whether the engine brings the page back now. A page a
    /// window shows reloads at once while the recovery budget lasts, and past
    /// it shows the failure until the person asks for the page again. A page
    /// nobody sees spends none of the budget and shows no failure, because the
    /// system most often ends a renderer nobody sees to take its memory back:
    /// it comes back once it is shown.
    public bool Crash(bool isShown, string domain, long code) {
        Documents++;
        if (isShown) return Stopped(domain, code);
        stoppedUnseen = (domain, code);
        shown = shown with { PendingUrl = null, IsLoading = false };
        return false;
    }

    /// A window shows the page that stopped while nobody saw it. Bringing it
    /// back counts against the budget as a stop in view does, so a page that
    /// stops again once shown still ends at the failure. Answers whether its
    /// engine brings it back.
    public bool Recover() {
        if (stoppedUnseen is not var (domain, code)) return false;
        stoppedUnseen = null;
        return Stopped(domain, code);
    }

    /// The renderer of a page a window shows stopped: it reloads while the
    /// budget lasts, and past it the page shows the failure.
    private bool Stopped(string domain, long code) {
        crashes++;
        if (ProcessRecoveryAction.For(crashes).Reloads) return true;
        var reason = new PageFailure(NavigationError.WebContentProcessStopped, shown.Url, ReplacedDocument: true, domain, code);
        failure = reason;
        NoteSiteControlFailure(reason);
        shown = shown with { PendingUrl = null, IsLoading = false };
        return false;
    }

    #endregion
}

using OhmKernel.Application;
using OhmKernel.Contracts;

using Xunit;

namespace OhmKernel.Tests;

/// A site's sign-in going along as its page moves to another engine: the site's
/// cookies alone, within the page's own profile, before the new engine opens
/// it, and never for a private page, a locked Space or data being cleared.
public sealed partial class BrowserContractsTests {
    private const string SignedInSite = "https://www.example.com/inbox";

    private static SiteCookie Cookie(string name, string value = "1", string domain = "example.com", bool httpOnly = true,
        DateTimeOffset? expires = null, CookieSameSite sameSite = CookieSameSite.Lax) =>
        new(name, value, domain, HostOnly: false, "/", expires, Secure: true, httpOnly, sameSite, Partition: null);

    /// Lets each engine answer that it keeps no cookies for any page on the move.
    private static void CarryNothing(OhmApp app, params (Engine Engine, RecordingEngine Binding)[] engines) {
        foreach (var (engine, binding) in engines)
            foreach (var read in binding.Commands.OfType<ReadSiteCookies>().ToArray())
                app.Report(engine, new SiteCookiesRead(read.ReadingId, []));
    }

    /// A WebKit page showing `SignedInSite` in a workspace of `kind`, which the
    /// person just moved to Chromium.
    private sealed class MovingPage : IDisposable {
        public OhmApp App { get; } = new();
        public RecordingEngine WebKitBinding { get; } = new();
        public RecordingEngine ChromiumBinding { get; } = new();
        public Engine WebKit { get; }
        public Engine Chromium { get; }
        public Guid Workspace { get; }
        public Guid Space { get; }
        public Guid Profile { get; }
        public Guid Page { get; } = Guid.NewGuid();

        public MovingPage(WorkspaceKind? kind = null, string document = SignedInSite, string? to = null) {
            WebKit = App.RegisterEngine(new(EngineKind.WebKit, EngineCapability.Required, IsDefault: true), WebKitBinding.Run);
            Chromium = App.RegisterEngine(new(EngineKind.Chromium, EngineCapability.Required, IsDefault: false), ChromiumBinding.Run);
            Workspace = kind is null ? TestWorkspaces.Open(App, SavedSession().Document["session"]!)
                : TestWorkspaces.Opened(App.Send(new OpenWorkspace(kind, Seed: null)));
            var space = App.Workspace(Workspace).Current.Spaces[0];
            (Space, Profile) = (space.Id, space.ProfileId);
            var window = Guid.NewGuid();
            App.Send(new OpenWindow(window, Workspace, Saved: false, null, Space, [], RestoresTabs: true));
            App.Send(new OpenPage(Page, Workspace, Space, null, window));
            App.Report(WebKit, new PageCreated(Page));
            App.Report(WebKit, new NavigationCommitted(Page, document, SameDocument: false));
            if (to is null) {
                App.Send(new Navigate(Page, document));
                App.Send(new RehostPage(Page, EngineKind.Chromium));
            } else {
                App.Send(new ChooseSiteEngine(Space, new WebAddress(to).Origin!, EngineKind.Chromium));
                App.Send(new Navigate(Page, to));
            }
            App.Report(WebKit, new BeforeUnloadAnswered(Page, Proceeds: true));
        }

        public ReadSiteCookies Reading(RecordingEngine binding) => Assert.Single(binding.Commands.OfType<ReadSiteCookies>());

        /// Each engine answers with the cookies it keeps.
        public void Answer(IReadOnlyList<SiteCookie> kept, IReadOnlyList<SiteCookie> held) {
            App.Report(WebKit, new SiteCookiesRead(Reading(WebKitBinding).ReadingId, kept));
            App.Report(Chromium, new SiteCookiesRead(Reading(ChromiumBinding).ReadingId, held));
        }

        public bool Created => ChromiumBinding.Commands.OfType<CreatePage>().Any();
        public WriteSiteCookies? Writing => ChromiumBinding.Commands.OfType<WriteSiteCookies>().SingleOrDefault();

        public void Dispose() => App.Dispose();
    }

    [Fact]
    public void AMovedPageOpensOnceItsNewEngineHoldsTheSitesCookiesOfItsOwnProfile() {
        using var moving = new MovingPage();
        // The engine the page leaves reads before it lets the page go.
        Assert.Equal([nameof(ReadSiteCookies), nameof(ClosePage)],
            moving.WebKitBinding.Commands.TakeLast(2).Select(command => command.GetType().Name));
        foreach (var binding in new[] { moving.WebKitBinding, moving.ChromiumBinding }) {
            var read = moving.Reading(binding);
            Assert.Equal((moving.Profile, "www.example.com"), (read.ProfileId, read.Host));
            Assert.Empty(read.SignInHosts);
        }
        var session = Cookie("session");
        moving.App.Report(moving.WebKit, new SiteCookiesRead(moving.Reading(moving.WebKitBinding).ReadingId, [session]));
        Assert.False(moving.Created);
        moving.App.Report(moving.Chromium, new SiteCookiesRead(moving.Reading(moving.ChromiumBinding).ReadingId, []));
        var writing = moving.Writing!;
        Assert.Equal((moving.Profile, SignedInSite, session), (writing.ProfileId, writing.Url, Assert.Single(writing.Cookies)));
        Assert.False(moving.Created);

        // Only the engine asked can say it is done, and no change ever shows a cookie, nor does one print its value.
        moving.App.Report(moving.WebKit, new SiteCookiesWritten(writing.WritingId));
        Assert.False(moving.Created);
        moving.App.Report(moving.Chromium, new SiteCookiesWritten(writing.WritingId));
        Assert.True(moving.Created);
        moving.App.Report(moving.Chromium, new PageCreated(moving.Page));
        Assert.Equal(new LoadPage(moving.Page, SignedInSite), moving.ChromiumBinding.Commands[^1]);
        Assert.DoesNotContain("session", Cookie("session", "session").ToString(), StringComparison.Ordinal);
    }

    [Fact]
    public void NothingIsReadOrWrittenForAPrivatePageALockedSpaceOrDataBeingCleared() {
        using (var hidden = new MovingPage(WorkspaceKind.Private)) {
            Assert.True(hidden.Created);
            Assert.Empty(hidden.WebKitBinding.Commands.Concat(hidden.ChromiumBinding.Commands).OfType<ReadSiteCookies>());
        }
        // The Space locks while the engines read.
        using (var locked = new MovingPage()) {
            locked.App.Send(new SetSpaceAccess(locked.Workspace, locked.Space, SpaceAccessPolicy.DeviceOwnerAuthentication));
            locked.Answer([Cookie("session")], []);
            Assert.Null(locked.Writing);
            Assert.True(locked.Created);
        }
        // Clearing what the site keeps must not bring it back, now or while the clear is still under way.
        using var clearing = new MovingPage();
        clearing.App.Send(new DeleteSiteData(Guid.NewGuid(), clearing.Profile, Ephemeral: false, ["example.com"], [BrowsingDataCategory.SiteData]));
        Assert.True(clearing.Created);
        clearing.Answer([Cookie("session")], []);
        Assert.Null(clearing.Writing);
        clearing.App.Report(clearing.Chromium, new PageCreated(clearing.Page));
        clearing.App.Send(new RehostPage(clearing.Page, EngineKind.WebKit));
        clearing.App.Report(clearing.Chromium, new BeforeUnloadAnswered(clearing.Page, Proceeds: true));
        Assert.Single(clearing.ChromiumBinding.Commands.OfType<ReadSiteCookies>());
    }

    [Fact]
    public void APageThatClosesOrHeadsElsewhereWhileItsSignInMovesIsCreatedAtMostOnce() {
        using (var closed = new MovingPage()) {
            closed.App.Send(new ReleasePage(closed.Page, KeepsState: false));
            closed.Answer([Cookie("session")], []);
            Assert.Null(closed.Writing);
            Assert.False(closed.Created);
            Assert.Empty(closed.ChromiumBinding.Commands.OfType<ClosePage>());
        }
        // An address the person asks for meanwhile is what the page loads.
        using var redirected = new MovingPage();
        redirected.App.Send(new Navigate(redirected.Page, "https://www.example.com/sent"));
        Assert.Empty(redirected.ChromiumBinding.Commands.OfType<LoadPage>());
        redirected.Answer([], []);
        redirected.Answer([], []);
        Assert.Single(redirected.ChromiumBinding.Commands.OfType<CreatePage>());
        redirected.App.Report(redirected.Chromium, new PageCreated(redirected.Page));
        Assert.Equal([new LoadPage(redirected.Page, "https://www.example.com/sent")],
            redirected.ChromiumBinding.Commands.OfType<LoadPage>());
    }

    /// Both engines may know the site. The one signed in wins, and otherwise
    /// the one the person was using the site in.
    [Fact]
    public void TheSignedInEnginesCookiesWinWhenBothEnginesKeepSome() {
        using (var moving = new MovingPage()) {
            moving.Answer([Cookie("session", "new"), Cookie("theme", httpOnly: false), Cookie("old", expires: DateTimeOffset.UnixEpoch)],
                [Cookie("session", "old"), Cookie("theme", httpOnly: false)]);
            Assert.Equal([Cookie("session", "new")], moving.Writing!.Cookies);
        }
        // Signed out where the page was, and signed in where it goes: the sign-in stays.
        using (var moving = new MovingPage()) {
            moving.Answer([Cookie("visit")], [Cookie("visit", "2"), Cookie("session")]);
            Assert.Null(moving.Writing);
            Assert.True(moving.Created);
        }
        // A site the person only heads to keeps what its own engine has, unless only the other is signed in.
        using (var moving = new MovingPage(document: "https://news.example/", to: SignedInSite)) {
            moving.Answer([Cookie("session", "stale")], [Cookie("session", "live")]);
            Assert.Null(moving.Writing);
        }
        using (var moving = new MovingPage(document: "https://news.example/", to: SignedInSite)) {
            moving.Answer([Cookie("session")], [Cookie("theme", httpOnly: false)]);
            Assert.Equal([Cookie("session")], moving.Writing!.Cookies);
        }
        // WebKit has no word for a cookie whose site set no SameSite, so Chromium keeps its own.
        using (var moving = new MovingPage()) {
            moving.Answer([Cookie("session", "new", sameSite: CookieSameSite.None)],
                [Cookie("session", "old", sameSite: CookieSameSite.Unspecified)]);
            Assert.Equal([Cookie("session", "new", sameSite: CookieSameSite.Unspecified)], moving.Writing!.Cookies);
        }
        // YouTube's sign-in is Google's, which never replaces another Google account.
        using (var moving = new MovingPage(document: "https://www.youtube.com/watch?v=1")) {
            Assert.Equal(["accounts.google.com"], moving.Reading(moving.WebKitBinding).SignInHosts);
            moving.Answer([Cookie("SID", "a", "youtube.com"), Cookie("SID", "a", "google.com")],
                [Cookie("SID", "b", "youtube.com"), Cookie("SID", "b", "google.com")]);
            Assert.Equal([Cookie("SID", "a", "youtube.com")], moving.Writing!.Cookies);
        }
        // YouTube gives every visitor cookies only the server reads, so neither engine's prove a sign-in.
        SiteCookie Visitor(string name) => Cookie(name, domain: "youtube.com");
        var session = Cookie("SID", domain: "youtube.com", httpOnly: false);
        using (var moving = new MovingPage(document: "https://news.example/", to: "https://www.youtube.com/")) {
            moving.Answer([Visitor("YSC"), session], [Visitor("YSC"), Visitor("GPS")]);
            Assert.Equal([session], moving.Writing!.Cookies);
        }
        using (var moving = new MovingPage(document: "https://www.youtube.com/")) {
            moving.Answer([Visitor("YSC"), Visitor("GPS")], [Visitor("YSC"), session]);
            Assert.Null(moving.Writing);
        }
        // A session without SID is one too, and two sessions that hold different cookies are both signed in.
        var secure = Cookie("__Secure-1PSID", domain: "youtube.com");
        using (var moving = new MovingPage(document: "https://news.example/", to: "https://www.youtube.com/")) {
            moving.Answer([secure], [Visitor("GPS")]);
            Assert.Equal([secure], moving.Writing!.Cookies);
        }
        using (var moving = new MovingPage(document: "https://news.example/", to: "https://www.youtube.com/")) {
            moving.Answer([session, secure], [secure with { Value = "live" }]);
            Assert.Null(moving.Writing);
        }
        // A third party's cookie, an empty one and one of another subdomain are no session of the site.
        foreach (var other in new[] { session with { Partition = "https://youtube.com" }, session with { Value = "" },
            session with { Domain = "music.youtube.com" } }) {
            using var moving = new MovingPage(document: "https://news.example/", to: "https://www.youtube.com/");
            moving.Answer([secure], [other]);
            Assert.Equal([secure], moving.Writing!.Cookies);
        }
    }

    /// Visiting a site signed out leaves cookies only its server reads, which
    /// must not pass for a sign-in and keep the real one away.
    [Fact]
    public void CookiesASignedOutVisitLeavesDoNotKeepTheSignInAway() {
        var month = DateTimeOffset.UtcNow.AddDays(30);
        var soon = DateTimeOffset.UtcNow.AddMinutes(30);
        static MovingPage Heading(string to) => new(document: "https://news.example/", to: to);

        // X names its session, and a visitor gets cookies there WebKit may no longer keep.
        SiteCookie OfX(string name, DateTimeOffset? expires = null, string domain = "x.com") => Cookie(name, domain: domain, expires: expires);
        using (var moving = Heading("https://x.com/home")) {
            moving.Answer([OfX("auth_token", month), OfX("kdt", month)],
                [OfX("__cf_bm", soon), OfX("att", soon), OfX("_twitter_sess"), OfX("guest_id", month)]);
            Assert.Equal([OfX("auth_token", month), OfX("kdt", month)], moving.Writing!.Cookies);
        }
        using (var moving = Heading("https://x.com/home")) {
            moving.Answer([OfX("auth_token", month), OfX("kdt", month)], [OfX("auth_token", month) with { Value = "other" }]);
            Assert.Null(moving.Writing);
        }
        // Its old address redirects to it on the engine the page is on by then.
        using (var moving = Heading("https://twitter.com/home")) {
            Assert.Equal(["x.com"], moving.Reading(moving.WebKitBinding).SignInHosts);
            moving.Answer([OfX("auth_token", month)], [OfX("guest_id", month, "twitter.com"), OfX("guest_id", month)]);
            Assert.Equal([OfX("auth_token", month)], moving.Writing!.Cookies);
        }

        // Any other site: what its visitor's engine alone keeps is a bot check's, a third party's,
        // another subdomain's, or gone within a day.
        foreach (var visit in new[] { Cookie("cf_clearance", expires: month), Cookie("__cf_bm", expires: soon),
            Cookie("widget", domain: "chat.test", expires: month) with { Partition = "https://example.com" },
            Cookie("shop", domain: "shop.example.com", expires: month), Cookie("guest", expires: soon), Cookie("visitor_session") }) {
            using var moving = Heading(SignedInSite);
            moving.Answer([Cookie("session", expires: month)], [visit]);
            Assert.Equal([Cookie("session", expires: month)], moving.Writing!.Cookies);
        }
        // A bot check beside an unnamed session does not prove the engine a page moves to is the one signed in.
        using (var moving = new MovingPage()) {
            moving.Answer([Cookie("session", "member")], [Cookie("session", "visitor"), Cookie("__cf_bm", expires: soon)]);
            Assert.Equal([Cookie("session", "member")], moving.Writing!.Cookies);
        }
        // Each engine keeps a lasting sign-in of its own, so the one the page heads to stands.
        using (var moving = Heading(SignedInSite)) {
            moving.Answer([Cookie("session", expires: month)], [Cookie("member", expires: month)]);
            Assert.Null(moving.Writing);
        }
    }

    /// Nothing tells which of two sessions of one name is newer, so a lasting
    /// cookie of a visitor's does not decide between them.
    [Fact]
    public void ALastingCookieDoesNotReplaceAnotherSessionOfTheSameName() {
        var month = DateTimeOffset.UtcNow.AddDays(30);
        SiteCookie[] kept = [Cookie("session", "stale"), Cookie("visitor", expires: month)];
        using (var moving = new MovingPage(document: "https://news.example/", to: SignedInSite)) {
            moving.Answer(kept, [Cookie("session", "live"), Cookie("csrf")]);
            Assert.Null(moving.Writing);
        }
        // One session on both engines is no conflict.
        using (var moving = new MovingPage(document: "https://news.example/", to: SignedInSite)) {
            moving.Answer(kept, [Cookie("session", "stale"), Cookie("csrf")]);
            Assert.Equal([Cookie("visitor", expires: month)], moving.Writing!.Cookies);
        }
        // What the other engine keeps for another host of the site signs nobody in to this one.
        using (var moving = new MovingPage(document: "https://news.example/", to: SignedInSite)) {
            moving.Answer([Cookie("session", "stale"), Cookie("cart", domain: "shop.example.com", expires: month)], [Cookie("session", "live")]);
            Assert.Null(moving.Writing);
        }
        // An engine with nothing of its own but a visitor's session of that name is not signed in.
        using (var moving = new MovingPage(document: "https://news.example/", to: SignedInSite)) {
            moving.Answer([Cookie("session", "member"), Cookie("remember", expires: month)], [Cookie("session", "visitor")]);
            Assert.Equal([Cookie("session", "member"), Cookie("remember", expires: month)], moving.Writing!.Cookies);
        }
    }

    /// The sign-in that goes along leaves what the engine keeps for a third
    /// party, another host of the site or a bot check as it is.
    [Fact]
    public void ACarriedSignInReplacesNothingButTheSession() {
        static SiteCookie[] Others(string value) => [Cookie("widget", value, "chat.test") with { Partition = "https://example.com" },
            Cookie("session", value, "shop.example.com"), Cookie("cf_clearance", value)];
        foreach (bool leavesSite in new[] { false, true }) {
            using var moving = leavesSite ? new MovingPage() : new MovingPage(document: "https://news.example/", to: SignedInSite);
            moving.Answer([Cookie("session", "member"), .. Others("webkit"), Cookie("new", domain: "shop.example.com")],
                [Cookie("theme", httpOnly: false), .. Others("chromium")]);
            Assert.Equal([Cookie("session", "member"), Cookie("new", domain: "shop.example.com")], moving.Writing!.Cookies);
        }
    }

    /// A page that leaves `example.com` for `www.example.com` leaves the same
    /// site. Two people's sites on one host's domain are not one.
    [Fact]
    public void OnlyAHostAndItsWwwAreOneSiteToLeave() {
        using (var moving = new MovingPage(document: "https://example.com/", to: SignedInSite)) {
            moving.Answer([Cookie("session", "used")], [Cookie("session", "stale")]);
            Assert.Equal([Cookie("session", "used")], moving.Writing!.Cookies);
        }
        foreach (string host in new[] { "github.io", "pages.dev" }) {
            using var moving = new MovingPage(document: $"https://a.{host}/", to: $"https://b.{host}/");
            moving.Answer([Cookie("session", "other", $"b.{host}")], [Cookie("session", "own", $"b.{host}")]);
            Assert.Null(moving.Writing);
        }
    }

    /// A tab opened on the engine its site is chosen for is signed in as one
    /// that moved there is, whether the person opened it or followed a link.
    [Fact]
    public void ANewTabTakesTheSignInToTheEngineChosenForItsSiteBeforeItLoads() {
        const string video = "https://www.youtube.com/watch?v=1";
        foreach (bool followed in new[] { false, true }) {
            var (app, webKit, webKitBinding, opener, workspace, window, space, _) = LivePage();
            using var disposal = app;
            var chromiumBinding = new RecordingEngine();
            var chromium = app.RegisterEngine(new EngineRegistration(EngineKind.Chromium, EngineCapability.Required, IsDefault: false),
                chromiumBinding.Run);
            app.Send(new ChooseSiteEngine(space, new WebAddress(video).Origin!, EngineKind.Chromium));
            Guid Open() {
                var (tab, page) = (Guid.NewGuid(), Guid.NewGuid());
                app.Send(new OpenTab(workspace, window, space, tab, new TabContent(video, View: null, Title: null), TabPlacement.Current,
                    AfterTabId: null, Shows: true));
                app.Send(new OpenPage(page, workspace, space, tab, window, OpenerPageId: followed ? opener : null));
                app.Send(new Navigate(page, video));
                return page;
            }
            var page = Open();
            var reads = new[] { webKitBinding, chromiumBinding }.Select(binding => Assert.Single(binding.Commands.OfType<ReadSiteCookies>())).ToArray();
            Assert.IsType<ReadSiteCookies>(Assert.Single(chromiumBinding.Commands));
            var session = Cookie("SID", domain: "youtube.com");
            app.Report(webKit, new SiteCookiesRead(reads[0].ReadingId, [session]));
            app.Report(chromium, new SiteCookiesRead(reads[1].ReadingId, []));
            var writing = Assert.IsType<WriteSiteCookies>(chromiumBinding.Commands[^1]);
            Assert.Equal([session], writing.Cookies);
            app.Report(chromium, new SiteCookiesWritten(writing.WritingId));
            Assert.Equal(page, Assert.IsType<CreatePage>(chromiumBinding.Commands[^1]).PageId);
            app.Report(chromium, new PageCreated(page));
            Assert.Equal([new LoadPage(page, video)], chromiumBinding.Commands.OfType<LoadPage>());

            // One closed while it waits is never created.
            var closed = Open();
            app.Send(new ReleasePage(closed, KeepsState: false));
            CarryNothing(app, (webKit, webKitBinding), (chromium, chromiumBinding));
            Assert.DoesNotContain(chromiumBinding.Commands, command => command is CreatePage create && create.PageId == closed);
        }
    }

    /// The sign-in comes from the engine that runs in the app even where the
    /// chosen engine would have opened the tab anyway: as the default, or as
    /// that of the page whose link opened it, unless that page shows the site.
    [Fact]
    public void ANewTabOnItsSitesEngineTakesTheSignInWhicheverEngineOpenedIt() {
        var (app, chromium, chromiumBinding, webKit, webKitBinding, opener, workspace, window, space, _) = ChromiumPage();
        using var disposal = app;
        app.Send(new ChooseSiteEngine(space, new WebAddress(SignedInSite).Origin!, EngineKind.Chromium));
        void Open(Guid? from) {
            var (tab, page) = (Guid.NewGuid(), Guid.NewGuid());
            app.Send(new OpenTab(workspace, window, space, tab, new TabContent(SignedInSite, View: null, Title: null), TabPlacement.Current,
                AfterTabId: null, Shows: true));
            app.Send(new OpenPage(page, workspace, space, tab, window, OpenerPageId: from));
        }
        app.Report(chromium, new NavigationCommitted(opener, "https://news.example/", SameDocument: false));
        foreach (var from in new Guid?[] { null, opener }) {
            webKitBinding.Commands.Clear();
            chromiumBinding.Commands.Clear();
            Open(from);
            Assert.IsType<ReadSiteCookies>(Assert.Single(webKitBinding.Commands));
            Assert.IsType<ReadSiteCookies>(Assert.Single(chromiumBinding.Commands));
            CarryNothing(app, (webKit, webKitBinding), (chromium, chromiumBinding));
            Assert.IsType<CreatePage>(chromiumBinding.Commands[^1]);
        }
        app.Report(chromium, new NavigationCommitted(opener, SignedInSite, SameDocument: false));
        webKitBinding.Commands.Clear();
        Open(opener);
        Assert.IsType<CreatePage>(chromiumBinding.Commands[^1]);
        Assert.Empty(webKitBinding.Commands);
    }

    /// An engine that is gone answers no reading, so a link followed from a page
    /// it still held opens without its sign-in.
    [Fact]
    public void ANewTabFromAPageOfARetiredEngineOpensWithoutWaitingForItsSignIn() {
        var (app, webKit, webKitBinding, opener, workspace, window, space, _) = LivePage();
        using var disposal = app;
        var chromiumBinding = new RecordingEngine();
        app.RegisterEngine(new EngineRegistration(EngineKind.Chromium, EngineCapability.Required, IsDefault: false), chromiumBinding.Run);
        app.Send(new ChooseSiteEngine(space, new WebAddress(SignedInSite).Origin!, EngineKind.Chromium));
        app.UnregisterEngine(webKit);
        var (tab, page) = (Guid.NewGuid(), Guid.NewGuid());
        app.Send(new OpenTab(workspace, window, space, tab, new TabContent(SignedInSite, View: null, Title: null), TabPlacement.Current,
            AfterTabId: null, Shows: true));
        app.Send(new OpenPage(page, workspace, space, tab, window, OpenerPageId: opener));
        Assert.Equal(page, Assert.IsType<CreatePage>(Assert.Single(chromiumBinding.Commands)).PageId);
        Assert.Empty(webKitBinding.Commands.OfType<ReadSiteCookies>());
    }

    /// WebKit builds its page as the platform asks for it, and nothing starts
    /// an engine only to read what it keeps.
    [Fact]
    public void ANewTabOnTheEngineThatRunsInTheAppIsCreatedAtOnce() {
        var (app, chromium, chromiumBinding, _, webKitBinding, _, workspace, window, space, _) = ChromiumPage();
        using var disposal = app;
        app.Send(new ChooseSiteEngine(space, new WebAddress(SignedInSite).Origin!, EngineKind.WebKit));
        var (_, page) = LiveTab(app, chromium, workspace, window, space, SignedInSite);
        Assert.Equal(page, Assert.IsType<CreatePage>(Assert.Single(webKitBinding.Commands)).PageId);
        Assert.Empty(chromiumBinding.Commands.OfType<ReadSiteCookies>());
    }
}

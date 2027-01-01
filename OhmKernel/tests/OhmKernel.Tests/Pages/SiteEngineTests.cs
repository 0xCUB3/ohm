using OhmKernel.Application;
using OhmKernel.Contracts;
using OhmKernel.Domain;

using Xunit;

namespace OhmKernel.Tests;

/// Which engine a site's pages open on: the device store keeps the choices
/// made in the persistent session, every other Space's choices live in
/// memory, and a tab's page opens on the engine chosen for its site.
public sealed partial class BrowserContractsTests {
    [Fact]
    public void AnEnginePreferenceSurvivesRelaunchAndAnUnavailableEngineWithoutStartingIt() {
        using var directory = new StorageDirectory();
        var origin = new SiteOrigin("https", "kept.example", 443);
        {
            var (app, _, _) = DeviceApp(directory);
            using var disposal = app;
            app.RegisterEngine(new EngineRegistration(EngineKind.Chromium, EngineCapability.Required, true), _ => { });
            app.RegisterEngine(new EngineRegistration(EngineKind.WebKit, EngineCapability.Required, false), _ => { });
            app.Send(new SelectDefaultEngine(EngineKind.WebKit));
            app.Send(new EditEngineRule(null, origin, EngineKind.Chromium));
        }
        {
            var (app, _, _) = DeviceApp(directory);
            using var disposal = app;
            var commands = new List<EngineCommand>();
            // The preference can be available before the composition default registers.
            app.RegisterEngine(new EngineRegistration(EngineKind.WebKit, EngineCapability.Required, false), commands.Add);
            app.RegisterEngine(new EngineRegistration(EngineKind.Chromium, EngineCapability.Required, true), commands.Add);
            Assert.Equal(EngineKind.WebKit, app.Query(new GetEnginePreferences()).DefaultEngine);
            Assert.Equal([new SiteEngineRule(origin, EngineKind.Chromium)], app.Query(new GetEnginePreferences()).Rules);
            Assert.Equal(EngineKind.WebKit, app.Drain().OfType<EnginesChanged>().Last().Roster.Engines.Single(engine => engine.IsDefault).Kind);
            Assert.Empty(commands);
        }
        {
            var (app, _, _) = DeviceApp(directory);
            using var disposal = app;
            app.RegisterEngine(new EngineRegistration(EngineKind.Chromium, EngineCapability.Required, true), _ => { });
            Assert.Equal(EngineKind.Chromium, app.Drain().OfType<EnginesChanged>().Last().Roster.Engines.Single(engine => engine.IsDefault).Kind);
            Assert.Equal(EngineKind.WebKit, app.Query(new GetEnginePreferences()).DefaultEngine);
        }
    }

    private static SiteOrigin? Origin(TabState tab) => tab.Url is { } url ? new WebAddress(url).Origin : null;

    /// The engine of the `CreatePage` that opened `page`, by the binding that ran it.
    private static EngineKind CreatedOn(Guid page, RecordingEngine chromium, RecordingEngine webKit) =>
        chromium.Commands.OfType<CreatePage>().Any(command => command.PageId == page) ? EngineKind.Chromium
        : webKit.Commands.OfType<CreatePage>().Any(command => command.PageId == page) ? EngineKind.WebKit
        : throw new InvalidOperationException("No engine created the page.");

    [Fact]
    public void AWindowWithAnOpenerStaysOnItsEngineAndALinkFollowsItsSitesChoice() {
        var session = TwoSpaceSession();
        var (space, profile) = (SpaceId(session["spaces"]![0]!), ProfileId(session["spaces"]![0]!));
        using var app = new OhmApp();
        var (chromiumBinding, webKitBinding) = (new RecordingEngine(), new RecordingEngine());
        var chromium = app.RegisterEngine(new EngineRegistration(EngineKind.Chromium, EngineCapability.Required, IsDefault: true),
            chromiumBinding.Run);
        var webKit = app.RegisterEngine(new EngineRegistration(EngineKind.WebKit, EngineCapability.Required, IsDefault: false),
            webKitBinding.Run);
        var workspace = TestWorkspaces.Open(app, session);
        var window = Guid.NewGuid();
        app.Send(new OpenWindow(window, workspace, Saved: false, null, null, [], RestoresTabs: true));
        const string signIn = "https://accounts.example/sign-in";
        app.Send(new ChooseSiteEngine(space, new WebAddress("https://video.example/").Origin!, EngineKind.WebKit));
        app.Send(new ChooseSiteEngine(space, new WebAddress(signIn).Origin!, EngineKind.Chromium));
        var (_, opener) = LiveTab(app, webKit, workspace, window, space, "https://video.example/login");
        Assert.Equal(EngineKind.WebKit, CreatedOn(opener, chromiumBinding, webKitBinding));

        // A window the page opens runs on WebKit, though the site it heads to chose Chromium.
        Guid Offer() {
            app.Report(webKit, new PageOffered(Guid.NewGuid(), profile, opener, WindowId: null, SpaceId: null, signIn, Foreground: true));
            var page = Assert.Single(app.Drain().OfType<OfferedPageAdopted>()).PageId;
            Assert.Equal(page, Assert.IsType<AdoptOfferedPage>(webKitBinding.Commands[^1]).PageId);
            app.Report(webKit, new PageCreated(page));
            return page;
        }
        EngineKind Hosting(Guid page) => app.Pages.Hosted(page)!.Engine.Kind;
        var popup = Offer();
        Assert.DoesNotContain(chromiumBinding.Commands, command => command is AdoptOfferedPage);

        // Its own navigations and redirects keep it there; an address the person asks for follows the site's choice.
        app.Report(webKit, new NavigationStarted(popup, signIn, SameDocument: false));
        app.Report(webKit, new PageStateChanged(popup, PageSnapshot.Blank with { PendingUrl = signIn }));
        Assert.Equal(EngineKind.WebKit, Hosting(popup));
        app.Send(new Navigate(popup, signIn));
        Assert.Equal(new CheckBeforeUnload(popup), webKitBinding.Commands[^1]);
        app.Report(webKit, new BeforeUnloadAnswered(popup, Proceeds: true));
        Assert.Equal(new ClosePage(popup, KeepsState: true), webKitBinding.Commands[^1]);
        CarryNothing(app, (webKit, webKitBinding), (chromium, chromiumBinding));
        Assert.Equal(popup, Assert.IsType<CreatePage>(chromiumBinding.Commands[^1]).PageId);

        // One a link without an opener opened follows the site's choice by itself.
        var blank = Offer();
        app.Send(new DetachPageFromOpener(blank));
        app.Report(webKit, new NavigationStarted(blank, signIn, SameDocument: false));
        Assert.Equal(EngineKind.Chromium, Hosting(blank));

        // Opting into the source's engine still respects a destination's own choice.
        app.Send(new SetAppPreferenceSwitch(workspace, AppPreferenceSwitch.KeepsLinksInSameEngine, true));
        Guid Follow(string url) {
            var (tab, page) = (Guid.NewGuid(), Guid.NewGuid());
            app.Send(new OpenTab(workspace, window, space, tab, new TabContent(url, View: null, Title: null), TabPlacement.Current,
                AfterTabId: null, Shows: true));
            app.Send(new OpenPage(page, workspace, space, tab, window, OpenerPageId: opener));
            return page;
        }
        Assert.Equal(EngineKind.Chromium, Hosting(Follow(signIn)));
        var followed = Follow("https://plain.example/");
        Assert.Equal(EngineKind.WebKit, Hosting(followed));
        app.Report(webKit, new PageCreated(followed));
        app.Report(webKit, new NavigationStarted(followed, signIn, SameDocument: false));
        Assert.Equal(EngineKind.Chromium, Hosting(followed));

        // A Peek has no address until its link loads, and an agent's hidden copy stays on the engine of the page it copies.
        var (peek, copy) = (Guid.NewGuid(), Guid.NewGuid());
        foreach (var (page, presentation) in new[] { (peek, TransientPresentation.Peek), (copy, TransientPresentation.Hidden) }) {
            app.Send(new OpenPage(page, workspace, space, null, window, presentation, OpenerPageId: opener));
            Assert.Equal(EngineKind.WebKit, CreatedOn(page, chromiumBinding, webKitBinding));
            app.Report(webKit, new PageCreated(page));
            app.Report(webKit, new NavigationStarted(page, signIn, SameDocument: false));
        }
        Assert.Equal((EngineKind.Chromium, EngineKind.WebKit), (Hosting(peek), Hosting(copy)));

        // A page the person opens follows the site's choice, as does one whose opener the core no longer hosts.
        var (typed, orphaned) = (Guid.NewGuid(), Guid.NewGuid());
        app.Send(new OpenPage(typed, workspace, space, null, window, TransientPresentation.QuickWindow));
        app.Send(new ReleasePage(peek, KeepsState: false));
        app.Send(new OpenPage(orphaned, workspace, space, null, window, TransientPresentation.Peek, OpenerPageId: peek));
        Assert.All(new[] { typed, orphaned }, page => Assert.Equal(EngineKind.Chromium, CreatedOn(page, chromiumBinding, webKitBinding)));
    }

    [Fact]
    public void NewTabLinksFollowTheDestinationRuleThenTheChosenDefaultUnlessTheyInherit() {
        var (app, chromium, chromiumBinding, webKit, webKitBinding, _, workspace, window, space, _) = ChromiumPage();
        using var disposal = app;
        const string discord = "https://discord.com/", video = "https://youtube.com/", reddit = "https://reddit.com/";
        var (source, opener) = LiveTab(app, chromium, workspace, window, space, discord);
        app.Report(chromium, new NavigationCommitted(opener, discord, SameDocument: false));
        foreach (var site in new[] { discord, video })
            app.Send(new ChooseSiteEngine(space, new WebAddress(site).Origin!, EngineKind.Chromium));
        app.Send(new SelectDefaultEngine(EngineKind.WebKit));

        Guid Follow(string url) {
            var (tab, page) = (Guid.NewGuid(), Guid.NewGuid());
            app.Send(new OpenTab(workspace, window, space, tab, new TabContent(url, View: null, Title: null), TabPlacement.Current,
                AfterTabId: source, Shows: false));
            app.Send(new OpenPage(page, workspace, space, tab, window, OpenerPageId: opener));
            Assert.Equal(source, app.Pages.Hosted(page)!.OpenerTabId);
            return page;
        }

        Assert.Equal(EngineKind.WebKit, CreatedOn(Follow(reddit), chromiumBinding, webKitBinding));
        Assert.Equal(EngineKind.Chromium, CreatedOn(Follow(discord + "channels/123"), chromiumBinding, webKitBinding));
        var ruled = Follow(video);
        // A different site chosen for Chromium checks for a WebKit sign-in before creation.
        Assert.IsType<ReadSiteCookies>(webKitBinding.Commands[^1]);
        CarryNothing(app, (webKit, webKitBinding), (chromium, chromiumBinding));
        Assert.Equal(EngineKind.Chromium, CreatedOn(ruled, chromiumBinding, webKitBinding));
        app.Report(chromium, new PageCreated(ruled));
        app.Report(chromium, new NavigationStarted(ruled, video, SameDocument: false));
        app.Report(chromium, new PageStateChanged(ruled, PageSnapshot.Blank with { PendingUrl = reddit }));
        Assert.Same(webKit, app.Pages.Hosted(ruled)!.Engine);

        app.Send(new SetAppPreferenceSwitch(workspace, AppPreferenceSwitch.KeepsLinksInSameEngine, true));
        Assert.Equal(EngineKind.Chromium, CreatedOn(Follow(reddit), chromiumBinding, webKitBinding));
        app.Send(new ChooseSiteEngine(space, new WebAddress(reddit).Origin!, EngineKind.WebKit));
        Assert.Equal(EngineKind.WebKit, CreatedOn(Follow(reddit), chromiumBinding, webKitBinding));

        // Typing a new address before the link commits replaces the opening navigation.
        app.Send(new SetAppPreferenceSwitch(workspace, AppPreferenceSwitch.KeepsLinksInSameEngine, false));
        var replaced = Follow(video);
        CarryNothing(app, (webKit, webKitBinding), (chromium, chromiumBinding));
        app.Report(chromium, new PageCreated(replaced));
        const string typed = "https://typed.example/";
        app.Send(new Navigate(replaced, typed));
        Assert.Equal(new LoadPage(replaced, typed), chromiumBinding.Commands[^1]);

        // A sign-in keeps its source, while an unrelated destination still follows its own rule.
        app.Send(new PressSignIn(opener, new CredentialOrigin("https", "discord.com", 443),
            new SignInSight(Asks: true, OffersWayOut: false, Account: null), "Sign in"));
        Assert.Equal(EngineKind.WebKit, CreatedOn(Follow(reddit), chromiumBinding, webKitBinding));
        const string provider = "https://login.example/authorize?client_id=discord&response_type=code";
        app.Send(new ChooseSiteEngine(space, new WebAddress(provider).Origin!, EngineKind.WebKit));
        var signingIn = Follow(provider);
        Assert.Equal(EngineKind.Chromium, CreatedOn(signingIn, chromiumBinding, webKitBinding));
        app.Report(chromium, new PageCreated(signingIn));
        app.Send(new LoadAddress(signingIn, provider));
        Assert.Equal(new LoadPage(signingIn, provider), chromiumBinding.Commands[^1]);
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public void ALinkUsesTheDefaultOnlyUntilItsFirstDocumentCommits(bool reloadInChromium) {
        var (app, chromium, chromiumBinding, webKit, webKitBinding, opener, workspace, window, space, source) = ChromiumPage();
        using var disposal = app;
        app.Send(new SelectDefaultEngine(EngineKind.WebKit));
        const string first = "https://first.example/", next = "https://next.example/", typed = "https://typed.example/";
        var (tab, page) = (Guid.NewGuid(), Guid.NewGuid());
        app.Send(new OpenTab(workspace, window, space, tab, new TabContent(first, null, null), TabPlacement.Current, source, Shows: true));
        app.Send(new OpenPage(page, workspace, space, tab, window, OpenerPageId: opener));
        app.Report(webKit, new PageCreated(page));
        app.Report(webKit, new NavigationCommitted(page, first, SameDocument: false));
        app.Report(webKit, new PageStateChanged(page, PageSnapshot.Blank with { Url = first }));

        if (reloadInChromium) {
            app.Send(new RehostPage(page, EngineKind.Chromium));
            app.Report(webKit, new BeforeUnloadAnswered(page, Proceeds: true));
            CarryNothing(app, (webKit, webKitBinding), (chromium, chromiumBinding));
            app.Report(chromium, new PageCreated(page));
            app.Report(chromium, new NavigationCommitted(page, first, SameDocument: false));
        } else {
            app.Send(new SelectDefaultEngine(EngineKind.Chromium));
        }

        var current = reloadInChromium ? chromium : webKit;
        var binding = reloadInChromium ? chromiumBinding : webKitBinding;
        app.Report(current, new NavigationStarted(page, next, SameDocument: false));
        Assert.Same(current, app.Pages.Hosted(page)!.Engine);
        app.Report(current, new NavigationCommitted(page, next, SameDocument: false));
        app.Send(new Navigate(page, typed));
        Assert.Equal(new LoadPage(page, typed), binding.Commands[^1]);
    }

    [Fact]
    public void AnAgentsDetachedLinkStillFollowsTheDestinationRule() {
        var (app, chromium, _, webKit, _, _, workspace, window, space, _) = ChromiumPage();
        using var disposal = app;
        app.Send(new SelectDefaultEngine(EngineKind.WebKit));
        var (tab, opener) = (Guid.NewGuid(), Guid.NewGuid());
        app.Send(new OpenAgentTab(workspace, space, tab, Guid.NewGuid(), "https://agent.example/"));
        app.Send(new OpenPage(opener, workspace, space, tab, window));
        app.Report(webKit, new PageCreated(opener));
        const string destination = "https://ruled.example/";
        app.Send(new ChooseSiteEngine(space, new WebAddress(destination).Origin!, EngineKind.Chromium));
        app.Report(webKit, new PageOffered(Guid.NewGuid(), app.Pages.Hosted(opener)!.ProfileId, opener, null, null, destination, true));
        var link = Assert.Single(app.Drain().OfType<OfferedPageAdopted>()).PageId;
        app.Report(webKit, new PageCreated(link));
        app.Send(new DetachPageFromOpener(link));
        app.Report(webKit, new NavigationStarted(link, destination, SameDocument: false));
        Assert.Same(chromium, app.Pages.Hosted(link)!.Engine);
    }

    [Fact]
    public void OnlyAnOfferedTabWithoutALiveOpenerOrSignInMovesToTheDefaultEngine() {
        var (app, chromium, chromiumBinding, webKit, webKitBinding, opener, workspace, _, space, source) = ChromiumPage();
        using var disposal = app;
        app.Send(new SelectDefaultEngine(EngineKind.WebKit));
        var profile = app.Pages.Hosted(opener)!.ProfileId;
        const string destination = "https://reddit.com/";
        Guid Offer(bool window = false, string url = destination) {
            app.Report(chromium, new PageOffered(Guid.NewGuid(), profile, opener, WindowId: null, window ? space : null,
                url, Foreground: true));
            var changes = app.Drain();
            var page = window ? Assert.Single(changes.OfType<OfferedWindowAdopted>()).PageId
                : Assert.Single(changes.OfType<OfferedPageAdopted>()).PageId;
            app.Report(chromium, new PageCreated(page));
            return page;
        }

        // Chromium can already have committed the link when the isolated frame answers.
        var link = Offer();
        app.Report(chromium, new NavigationCommitted(link, destination, SameDocument: false));
        Assert.Same(chromium, app.Pages.Hosted(link)!.Engine);
        app.Send(new DetachPageFromOpener(link));
        Assert.Same(webKit, app.Pages.Hosted(link)!.Engine);
        Assert.Equal(source, app.Pages.Hosted(link)!.OpenerTabId);
        CarryNothing(app, (chromium, chromiumBinding), (webKit, webKitBinding));
        app.Report(webKit, new PageCreated(link));
        Assert.Equal(new LoadPage(link, destination), Assert.Single(webKitBinding.Commands.OfType<LoadPage>()));

        // After a late detach the replacement load no longer consults the default.
        app.Send(new SelectDefaultEngine(EngineKind.Chromium));
        app.Report(webKit, new NavigationStarted(link, destination, SameDocument: false));
        Assert.Same(webKit, app.Pages.Hosted(link)!.Engine);
        app.Send(new SelectDefaultEngine(EngineKind.WebKit));

        // A held navigation may have started before adoption, with no start event for the new page.
        var early = Offer();
        app.Report(chromium, new NavigationCommitted(early, "about:blank", SameDocument: false));
        app.Send(new DetachPageFromOpener(early));
        app.Report(chromium, new NavigationCommitted(early, destination, SameDocument: false));
        Assert.Same(webKit, app.Pages.Hosted(early)!.Engine);

        // A delayed answer cannot send the second navigation to a different engine.
        var later = Offer();
        app.Report(chromium, new NavigationCommitted(later, destination, SameDocument: false));
        app.Report(chromium, new NavigationStarted(later, "https://later.example/", SameDocument: false));
        app.Send(new DetachPageFromOpener(later));
        Assert.Same(chromium, app.Pages.Hosted(later)!.Engine);

        app.Report(chromium, new NavigationCommitted(later, "https://later.example/", SameDocument: false));
        Assert.Same(chromium, app.Pages.Hosted(later)!.Engine);

        void Stays(Guid page, string url = destination) {
            app.Send(new DetachPageFromOpener(page));
            app.Report(chromium, new NavigationStarted(page, url, SameDocument: false));
            Assert.Same(chromium, app.Pages.Hosted(page)!.Engine);
        }
        app.Send(new SetAppPreferenceSwitch(workspace, AppPreferenceSwitch.KeepsLinksInSameEngine, true));
        Stays(Offer());
        app.Send(new SetAppPreferenceSwitch(workspace, AppPreferenceSwitch.KeepsLinksInSameEngine, false));
        app.Send(new ChooseSiteEngine(space, new WebAddress(destination).Origin!, EngineKind.WebKit));
        // The late answer still releases the tab for future website rules.
        app.Report(chromium, new NavigationStarted(later, destination, SameDocument: false));
        Assert.Same(webKit, app.Pages.Hosted(later)!.Engine);
        Stays(Offer(window: true));
        var origin = new WebAddress(TabUrl(app, workspace, space, source)).Origin!;
        app.Send(new PressSignIn(opener, new CredentialOrigin(origin.Scheme, origin.Host, origin.Port),
            new SignInSight(Asks: true, OffersWayOut: false, Account: null), "Sign in"));
        Assert.Equal(SignInStage.Asked, app.Pages.Hosted(opener)!.SignIn.Stage);
        const string provider = "https://login.example/authorize?client_id=discord&response_type=code";
        app.Send(new ChooseSiteEngine(space, new WebAddress(provider).Origin!, EngineKind.WebKit));
        var signingIn = Offer(url: provider);
        Assert.Same(app.Pages.Hosted(opener)!.SignIn, app.Pages.Hosted(signingIn)!.SignIn);
        Stays(signingIn, provider);

        var unrelated = Offer();
        Assert.Equal(SignInStage.None, app.Pages.Hosted(unrelated)!.SignIn.Stage);
        app.Send(new DetachPageFromOpener(unrelated));
        app.Report(chromium, new NavigationStarted(unrelated, destination, SameDocument: false));
        Assert.Same(webKit, app.Pages.Hosted(unrelated)!.Engine);
    }

    /// A server's redirect reaches a site as a link to it does: youtube.com
    /// goes to www.youtube.com, where the choice was made.
    [Fact]
    public void ARedirectToASiteChosenForAnotherEngineMovesThePageThereOnce() {
        var (app, webKit, webKitBinding, page, _, _, space, _) = LivePage();
        using var disposal = app;
        var chromiumBinding = new RecordingEngine();
        var chromium = app.RegisterEngine(new EngineRegistration(EngineKind.Chromium, EngineCapability.Required, IsDefault: false),
            chromiumBinding.Run);
        const string typed = "https://youtube.com/", reached = "https://www.youtube.com/";
        app.Send(new ChooseSiteEngine(space, new WebAddress(reached).Origin!, EngineKind.Chromium));
        app.Send(new Navigate(page, typed));
        app.Report(webKit, new NavigationStarted(page, typed, SameDocument: false));
        app.Report(webKit, new PageStateChanged(page, PageSnapshot.Blank with { PendingUrl = typed }));
        Assert.Equal(EngineKind.WebKit, app.Pages.Hosted(page)!.Engine.Kind);
        app.Report(webKit, new PageStateChanged(page, PageSnapshot.Blank with { PendingUrl = reached }));
        Assert.Equal(new ClosePage(page, KeepsState: true), webKitBinding.Commands[^1]);
        app.Report(webKit, new PageStateChanged(page, PageSnapshot.Blank with { PendingUrl = reached }));
        CarryNothing(app, (webKit, webKitBinding), (chromium, chromiumBinding));
        app.Report(chromium, new PageCreated(page));
        Assert.Equal([new LoadPage(page, reached)], chromiumBinding.Commands.OfType<LoadPage>());

        // Reloaded in WebKit, it stays there on the site, redirects included.
        app.Send(new RehostPage(page, EngineKind.WebKit));
        app.Report(chromium, new BeforeUnloadAnswered(page, Proceeds: true));
        CarryNothing(app, (webKit, webKitBinding), (chromium, chromiumBinding));
        app.Report(webKit, new PageCreated(page));
        app.Report(webKit, new PageStateChanged(page, PageSnapshot.Blank with { PendingUrl = reached + "feed" }));
        Assert.Equal(EngineKind.WebKit, app.Pages.Hosted(page)!.Engine.Kind);
    }

    /// An address typed again is a new navigation, though the page's history
    /// holds it, and its redirect moves the page. A swipe back to it does not.
    [Fact]
    public void ATypedAddressThePageVisitedBeforeStillFollowsItsRedirectToAnotherEngine() {
        var (app, webKit, _, page, _, _, space, _) = LivePage();
        using var disposal = app;
        app.RegisterEngine(new EngineRegistration(EngineKind.Chromium, EngineCapability.Required, IsDefault: false), _ => { });
        const string typed = "https://youtube.com/", reached = "https://www.youtube.com/", shown = "https://plain.example/";
        app.Send(new ChooseSiteEngine(space, new WebAddress(reached).Origin!, EngineKind.Chromium));
        EngineKind RedirectedFrom(string url) {
            app.Report(webKit, new NavigationStarted(page, url, SameDocument: false));
            app.Report(webKit, new PageStateChanged(page, PageSnapshot.Blank with { Url = shown, PendingUrl = url }));
            app.Report(webKit, new PageStateChanged(page, PageSnapshot.Blank with { Url = shown, PendingUrl = reached }));
            return app.Pages.Hosted(page)!.Engine.Kind;
        }
        app.Send(new Navigate(page, shown));
        app.Report(webKit, new NavigationStarted(page, shown, SameDocument: false));
        app.Report(webKit, new NavigationCommitted(page, shown, SameDocument: false));
        app.Report(webKit, new PageHistoryReported(page,
            [new PageHistoryEntry(Guid.NewGuid(), typed, ""), new PageHistoryEntry(Guid.NewGuid(), shown, "")], 1));

        Assert.Equal(EngineKind.WebKit, RedirectedFrom(typed));
        app.Send(new Navigate(page, typed));
        Assert.Equal(EngineKind.Chromium, RedirectedFrom(typed));
    }

    /// Two sites that redirect to each other from different engines move the
    /// page once, and its next navigation may move it again.
    [Fact]
    public void SitesThatRedirectToEachOtherFromDifferentEnginesMoveThePageOnce() {
        var (app, webKit, webKitBinding, page, _, _, space, _) = LivePage();
        using var disposal = app;
        var chromiumBinding = new RecordingEngine();
        var chromium = app.RegisterEngine(new EngineRegistration(EngineKind.Chromium, EngineCapability.Required, IsDefault: false),
            chromiumBinding.Run);
        const string first = "https://first.example/", second = "https://second.example/";
        app.Send(new ChooseSiteEngine(space, new WebAddress(first).Origin!, EngineKind.WebKit));
        app.Send(new ChooseSiteEngine(space, new WebAddress(second).Origin!, EngineKind.Chromium));
        EngineKind Hosting() => app.Pages.Hosted(page)!.Engine.Kind;
        // Each engine starts the load it is given and is redirected to the other site.
        int Redirect() {
            int moves = 0;
            while (moves < 10) {
                var (kind, engine, from, to) = Hosting() == EngineKind.WebKit ? (EngineKind.WebKit, webKit, first, second)
                    : (EngineKind.Chromium, chromium, second, first);
                app.Report(engine, new NavigationStarted(page, from, SameDocument: false));
                app.Report(engine, new PageStateChanged(page, PageSnapshot.Blank with { PendingUrl = from }));
                app.Report(engine, new PageStateChanged(page, PageSnapshot.Blank with { PendingUrl = to }));
                if (Hosting() == kind) break;
                moves++;
                CarryNothing(app, (webKit, webKitBinding), (chromium, chromiumBinding));
                app.Report(kind == EngineKind.WebKit ? chromium : webKit, new PageCreated(page));
            }
            return moves;
        }
        app.Send(new Navigate(page, first));
        Assert.Equal(1, Redirect());
        Assert.Equal(EngineKind.Chromium, Hosting());

        // The chain goes on within Chromium. Once a document ends it, a redirect may move the page again.
        app.Report(chromium, new PageStateChanged(page, PageSnapshot.Blank with { PendingUrl = second }));
        app.Report(chromium, new PageStateChanged(page, PageSnapshot.Blank with { PendingUrl = first }));
        Assert.Equal(EngineKind.Chromium, Hosting());
        app.Report(chromium, new NavigationCommitted(page, second, SameDocument: false));
        app.Report(chromium, new PageStateChanged(page, PageSnapshot.Blank with { Url = second }));
        app.Report(chromium, new NavigationStarted(page, "https://plain.example/", SameDocument: false));
        app.Report(chromium, new PageStateChanged(page, PageSnapshot.Blank with { PendingUrl = first }));
        Assert.Equal(EngineKind.WebKit, Hosting());

        // So may one of an address the person asks for before any document came.
        CarryNothing(app, (webKit, webKitBinding), (chromium, chromiumBinding));
        app.Report(webKit, new PageCreated(page));
        app.Send(new Navigate(page, first));
        Assert.Equal(1, Redirect());
    }

    [Fact]
    public void ATabsPageOpensOnTheEngineChosenForItsSiteAndOnlyThePersistentSessionsChoicesAreKept() {
        using var directory = new StorageDirectory();
        Guid spaceId, chosenTab, otherTab;
        SiteOrigin site;
        {
            var (app, workspace, _) = DeviceApp(directory);
            using var disposal = app;
            var (chromium, webKit) = (new RecordingEngine(), new RecordingEngine());
            var chromiumEngine = app.RegisterEngine(new EngineRegistration(EngineKind.Chromium, EngineCapability.Required, IsDefault: true),
                chromium.Run);
            app.RegisterEngine(new EngineRegistration(EngineKind.WebKit, EngineCapability.Required, IsDefault: false), webKit.Run);
            spaceId = app.Workspace(workspace).Current.Spaces.First(space => space.Settings.AccessPolicy == SpaceAccessPolicy.Open).Id;
            var window = Guid.NewGuid();
            app.Send(new OpenWindow(window, workspace, Saved: false, null, spaceId, [], RestoresTabs: true));
            foreach (var address in new[] { "https://video.example/watch", "https://news.example/today" })
                app.Send(new OpenAddress(workspace, window, spaceId, Guid.NewGuid(), address));
            var space = app.Workspace(workspace).Current.Spaces.Single(space => space.Id == spaceId);
            var tabs = new[] { "video.example", "news.example" }.Select(host => space.Tabs.Single(tab => Origin(tab)?.Host == host)).ToArray();
            (chosenTab, otherTab, site) = (tabs[0].Id, tabs[1].Id, Origin(tabs[0])!);

            // Before any choice, the page opens on the default engine and keeps its state when it closes.
            var before = Guid.NewGuid();
            app.Send(new OpenPage(before, workspace, spaceId, chosenTab, window));
            Assert.Equal(EngineKind.Chromium, CreatedOn(before, chromium, webKit));
            app.Report(chromiumEngine, new PageCreated(before));
            app.Send(new ReleasePage(before, KeepsState: true));
            app.Report(chromiumEngine, new PageClosed(before, new PageRestoreState(tabs[0].Url!, [1, 2, 3])));

            // The site's next page opens on the chosen engine, which never takes what another engine kept.
            app.Send(new ChooseSiteEngine(spaceId, site, EngineKind.WebKit));
            var chosen = Guid.NewGuid();
            app.Send(new OpenPage(chosen, workspace, spaceId, chosenTab, window));
            Assert.Equal(new CreatePage(chosen, space.ProfileId, IsPrivate: false, window, RestoreState: null),
                webKit.Commands.OfType<CreatePage>().Single());
            var other = Guid.NewGuid();
            app.Send(new OpenPage(other, workspace, spaceId, otherTab, window));
            Assert.Equal(EngineKind.Chromium, CreatedOn(other, chromium, webKit));

            // A private Space's choice holds there alone and stays in memory.
            var privateWorkspace = TestWorkspaces.Opened(app.Send(new OpenWorkspace(WorkspaceKind.Private, Seed: null)));
            var privateSpace = app.Workspace(privateWorkspace).Current.Spaces.Single().Id;
            var otherSite = Origin(tabs[1])!;
            app.Send(new ChooseSiteEngine(privateSpace, otherSite, EngineKind.WebKit));
            app.Send(new ReleasePage(other, KeepsState: false));
            var stillDefault = Guid.NewGuid();
            app.Send(new OpenPage(stillDefault, workspace, spaceId, otherTab, window));
            Assert.Equal(EngineKind.Chromium, CreatedOn(stillDefault, chromium, webKit));

            // An engine this device did not register, an origin that is not one and a locked Space are refused.
            using (var webKitOnly = new OhmApp()) {
                webKitOnly.RegisterEngine(new EngineRegistration(EngineKind.WebKit, EngineCapability.Required, IsDefault: true), _ => { });
                Assert.Equal(new UnregisteredEngine(EngineKind.Chromium), Assert.Throws<Rejected>(() =>
                    webKitOnly.Send(new ChooseSiteEngine(Guid.NewGuid(), site, EngineKind.Chromium))).Rejection);
            }
            var blank = new SiteOrigin("https", "", 443);
            Assert.Equal(new InvalidSiteOrigin(blank), Assert.Throws<Rejected>(() =>
                app.Send(new ChooseSiteEngine(spaceId, blank, EngineKind.WebKit))).Rejection);
            var guarded = app.Workspace(workspace).Current.Spaces.First(space => space.Settings.AccessPolicy != SpaceAccessPolicy.Open).Id;
            app.Send(new LockSpace(guarded));
            Assert.Equal(new SpaceLocked(guarded), Assert.Throws<Rejected>(() =>
                app.Send(new ChooseSiteEngine(guarded, site, EngineKind.WebKit))).Rejection);
        }

        // The persistent session's choice is kept, and the private Space's is not.
        var (relaunched, persistent, _) = DeviceApp(directory);
        using var relaunchedDisposal = relaunched;
        var (chromiumAgain, webKitAgain) = (new RecordingEngine(), new RecordingEngine());
        relaunched.RegisterEngine(new EngineRegistration(EngineKind.Chromium, EngineCapability.Required, IsDefault: true),
            chromiumAgain.Run);
        relaunched.RegisterEngine(new EngineRegistration(EngineKind.WebKit, EngineCapability.Required, IsDefault: false), webKitAgain.Run);
        var relaunchedWindow = Guid.NewGuid();
        relaunched.Send(new OpenWindow(relaunchedWindow, persistent, Saved: false, null, null, [], RestoresTabs: true));
        var (kept, unkept) = (Guid.NewGuid(), Guid.NewGuid());
        relaunched.Send(new OpenPage(kept, persistent, spaceId, chosenTab, relaunchedWindow));
        relaunched.Send(new OpenPage(unkept, persistent, spaceId, otherTab, relaunchedWindow));
        Assert.Equal(EngineKind.WebKit, CreatedOn(kept, chromiumAgain, webKitAgain));
        Assert.Equal(EngineKind.Chromium, CreatedOn(unkept, chromiumAgain, webKitAgain));
    }
}

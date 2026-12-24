using OhmKernel.Application;
using OhmKernel.Contracts;
using OhmKernel.Domain;

using Xunit;

namespace OhmKernel.Tests;

/// What Ohm learns of a sign-in with an account the person has elsewhere: only
/// one that a site asked for, that reached a provider, and that came back to
/// that site signed in.
public sealed class SignInWatchTests : IDisposable {
    #region Variables

    private const string Site = "https://leetcode.com/accounts/login/?next=%2F";
    private const string Google = "https://accounts.google.com/o/oauth2/v2/auth?client_id=1&redirect_uri=https%3A%2F%2Fleetcode.com%2Fcallback&response_type=code";
    private const string Callback = "https://leetcode.com/callback?code=4%2F0A&state=x";

    private static readonly SignInSight Asking = new(Asks: true, OffersWayOut: false, Account: null);
    private static readonly SignInSight SignedIn = new(Asks: false, OffersWayOut: true, Account: null);
    private static readonly SignInSight Plain = new(Asks: false, OffersWayOut: false, Account: null);

    private readonly TestClock clock = new(DateTimeOffset.UnixEpoch.AddYears(56));
    private readonly OhmApp app;
    private readonly Engine engine;
    private readonly (Guid Workspace, Guid Window, Guid Space, Guid Profile) home;
    private readonly Guid page;

    #endregion

    #region Constructors

    public SignInWatchTests() {
        app = new OhmApp(new AppConfiguration(null, DevicePlatform.Desktop), clock, new SystemIdSource());
        engine = app.RegisterEngine(new EngineRegistration(EngineKind.WebKit, EngineCapability.Required, IsDefault: true), _ => { });
        var fixture = BrowserContractsTests.SavedSession();
        var workspace = TestWorkspaces.Open(app, fixture.Document["session"]!, null);
        var window = Guid.NewGuid();
        app.Send(new OpenWindow(window, workspace, Saved: false, null, null, [], RestoresTabs: true));
        home = (workspace, window, fixture.Space, app.Workspace(workspace).Current.Spaces.Single(space => space.Id == fixture.Space).ProfileId);
        page = Open(home.Workspace, home.Window, home.Space, fixture.Tab);
    }

    public void Dispose() => app.Dispose();

    #endregion

    #region Actions - Learning

    [Fact]
    public void ARedirectToAProviderAndBackSignedInIsRememberedWithTheAccountItsPageNamed() {
        Commit(page, Site);
        Press(page, Asking, "Continue with Google");
        Assert.Equal(SignInStage.Asked, Stage);
        Commit(page, Google);
        See(page, Plain with { Account = "first@gmail.com" });
        Press(page, Plain with { Account = "alex@gmail.com" }, "alex@gmail.com");
        Commit(page, "https://accounts.google.com/signin/oauth/id?part=1");
        Heads(page, Callback);
        Commit(page, "https://leetcode.com/");
        Assert.Equal(SignInStage.Back, Stage);

        // One look is not enough: the page may still be drawing itself.
        Assert.Null(See(page, SignedIn));
        clock.Now += TimeSpan.FromSeconds(1);
        var learned = See(page, SignedIn);
        Assert.Equal((home.Space, page), (learned!.SpaceId, learned.PageId));
        Assert.Equal((Origin("leetcode.com"), "google", "alex@gmail.com", "/accounts/login/", "Continue with Google"),
            (learned.SignIn.Site, learned.SignIn.Provider, learned.SignIn.Account, learned.SignIn.Page, learned.SignIn.Control));
        Assert.Equal(SignInStage.None, Stage);
        Assert.Null(See(page, SignedIn));
    }

    [Fact]
    public void AWindowThatClosesItselfComesBackAndOneThePersonClosesDoesNot() {
        foreach (bool byItself in (bool[])[true, false]) {
            Commit(page, Site);
            Press(page, Asking, "Google");
            var window = Popup();
            Commit(window, Google + "&login_hint=alex%40gmail.com");
            Assert.Equal(SignInStage.Away, Stage);
            Assert.Null(Proves(page, SignedIn));
            if (byItself) app.Report(engine, new PageCloseRequested(window));
            else app.Send(new ReleasePage(window, KeepsState: false));
            Assert.Equal(byItself ? SignInStage.Back : SignInStage.None, Stage);
            Assert.Equal(byItself ? "alex@gmail.com" : null, Proves(page, SignedIn)?.SignIn.Account);
        }
    }

    [Fact]
    public void ACallbackWindowProvesNothingAboutTheSiteThatOpenedIt() {
        Commit(page, Site);
        Press(page, Asking, "Google");
        var window = Popup();
        Commit(window, Google);
        Commit(window, Callback);
        Assert.Null(Proves(window, SignedIn));
        Assert.Null(Proves(page, Asking));
        Assert.NotNull(Proves(page, Plain));
    }

    [Theory]
    [InlineData("https://leetcode.com/callback?error=access_denied")]
    [InlineData("https://leetcode.com/callback?denied=token")]
    public void ARefusedSignInTeachesNothing(string answer) {
        Commit(page, Site);
        Press(page, Asking, "Google");
        Commit(page, Google);
        Commit(page, answer);
        Assert.Equal(SignInStage.None, Stage);
        Assert.Null(Proves(page, SignedIn));
    }

    [Fact]
    public void ASignInThatNeverShowsItWorkedTeachesNothing() {
        Commit(page, Site);
        Press(page, Asking, "Google");
        Commit(page, Google);
        Commit(page, Site);
        Assert.Null(Proves(page, Asking));
        // Another press on the page that still asks is another way in, a password's perhaps.
        Press(page, Asking, "Sign In");
        Assert.Null(Proves(page, SignedIn));

        Commit(page, Google);
        Commit(page, Site);
        clock.Now += TimeSpan.FromMinutes(2);
        Assert.Null(Proves(page, SignedIn));
    }

    [Fact]
    public void ConnectingAServiceToAnAccountThatIsSignedInIsNoSignIn() {
        Commit(page, "https://linear.app/settings");
        clock.Now += TimeSpan.FromMinutes(1);
        Press(page, SignedIn, "Connect GitHub");
        // The site's own page sends it on by itself, soon after it loads.
        Commit(page, "https://linear.app/connect/github");
        Commit(page, "https://github.com/login/oauth/authorize?client_id=1");
        Commit(page, "https://linear.app/settings?code=1");
        Assert.Null(Proves(page, SignedIn));
    }

    [Fact]
    public void ASiteThatSendsThePersonToTheirOrganizationByItselfIsRememberedByItsHost() {
        Heads(page, "https://canvas.mit.edu/");
        Heads(page, "https://idp.mit.edu/idp/profile/SAML2/Redirect/SSO?SAMLRequest=fZ");
        Assert.Equal(SignInStage.Away, Stage);
        Commit(page, "https://idp.mit.edu/idp/profile/SAML2/Redirect/SSO?execution=e1s1");
        Commit(page, "https://canvas.mit.edu/?login_success=1");
        var learned = Proves(page, Plain)!.SignIn;
        Assert.Equal((Origin("canvas.mit.edu"), "idp.mit.edu", null), (learned.Site, learned.Provider, learned.Control));
    }

    [Fact]
    public void ASitesOwnSignInHostStaysTheSiteAndTheCompanyPeopleKnowStaysTheProvider() {
        Commit(page, "https://chatgpt.com/");
        Press(page, Asking, "Log in");
        Commit(page, "https://auth.openai.com/authorize?client_id=1&redirect_uri=https%3A%2F%2Fchatgpt.com%2Fcallback");
        Press(page, Asking, "Continue with Google");
        Commit(page, Google);
        // A work account signs in with its company, which is still Google to the person.
        Commit(page, "https://company.okta.com/app/saml?SAMLRequest=fZ");
        Commit(page, "https://auth.openai.com/callback?code=1");
        Commit(page, "https://chatgpt.com/");
        var learned = Proves(page, SignedIn)!.SignIn;
        Assert.Equal((Origin("chatgpt.com"), "google"), (learned.Site, learned.Provider));
        Assert.Equal([Origin("auth.openai.com")], learned.OtherSites);
    }

    [Fact]
    public void ASearchThatLeadsToASiteIsNotTheSiteSignedInTo() {
        Commit(page, "https://www.search.example/");
        Press(page, Asking, "Canvas");
        Heads(page, "https://canvas.school.edu/");
        Heads(page, "https://login.microsoftonline.com/common/saml2?SAMLRequest=fZ");
        Commit(page, "https://login.microsoftonline.com/common/saml2?SAMLRequest=fZ");
        Commit(page, "https://canvas.school.edu/");
        Assert.Equal((Origin("canvas.school.edu"), "microsoft"), Proves(page, SignedIn) is { SignIn: var learned }
            ? (learned.Site, learned.Provider) : default);
    }

    [Fact]
    public void AProvidersOwnButtonInAFrameSignsInWithoutAPageOfItsOwn() {
        Commit(page, "https://news.example/");
        app.Send(new PressSignIn(page, Origin("accounts.google.com"), Asking with { Account = "alex@gmail.com" }, "Continue as Alex"));
        Assert.Null(Proves(page, Asking));
        Assert.Equal(("google", "alex@gmail.com"), Proves(page, Plain) is { SignIn: var learned } ? (learned.Provider, learned.Account) : default);
    }

    [Fact]
    public void APrivateWindowTeachesNothing() {
        var workspace = TestWorkspaces.Opened(app.Send(new OpenWorkspace(WorkspaceKind.Private, Seed: null)));
        var window = Guid.NewGuid();
        app.Send(new OpenWindow(window, workspace, Saved: false, null, null, [], RestoresTabs: true));
        var secret = Open(workspace, window, app.Workspace(workspace).Current.Spaces.Single().Id, null);
        Commit(secret, Site);
        Press(secret, Asking, "Google");
        Commit(secret, Google);
        Commit(secret, Callback);
        Assert.Null(Proves(secret, SignedIn));
    }

    #endregion

    #region Actions - Steps

    private SignInStage Stage => app.Pages.Hosted(page)!.State.SignIn;

    private static CredentialOrigin Origin(string host) => new("https", host, 443);

    private Guid Open(Guid workspace, Guid window, Guid space, Guid? tab) {
        var opened = Guid.NewGuid();
        app.Send(new OpenPage(opened, workspace, space, tab, window));
        app.Report(engine, new PageCreated(opened));
        app.Drain();
        return opened;
    }

    private Guid Popup() {
        app.Report(engine, new PageOffered(Guid.NewGuid(), home.Profile, page, WindowId: null, home.Space, "about:blank", Foreground: true));
        var window = Assert.Single(app.Drain().OfType<OfferedWindowAdopted>()).PageId;
        app.Report(engine, new PageCreated(window));
        return window;
    }

    private void Heads(Guid shown, string url) =>
        app.Report(engine, new PageStateChanged(shown, PageSnapshot.Blank with { PendingUrl = url }));

    private void Commit(Guid shown, string url) {
        Heads(shown, url);
        app.Report(engine, new NavigationCommitted(shown, url, SameDocument: false));
    }

    private void Press(Guid shown, SignInSight sight, string control) =>
        app.Send(new PressSignIn(shown, OriginShown(shown), sight, control));

    private CredentialOrigin OriginShown(Guid shown) {
        var origin = new WebAddress(app.Pages.Hosted(shown)!.DocumentAddress!).Origin!;
        return new(origin.Scheme, origin.Host, origin.Port);
    }

    private SignedInWithProvider? See(Guid shown, SignInSight sight) =>
        app.Send(new SeeSignIn(shown, sight)).OfType<SignedInWithProvider>().SingleOrDefault();

    /// What `shown` proves by going on showing `sight` for long enough.
    private SignedInWithProvider? Proves(Guid shown, SignInSight sight) {
        var first = See(shown, sight);
        clock.Now += TimeSpan.FromSeconds(2);
        return first ?? See(shown, sight);
    }

    #endregion
}

using System.Text;

using OhmKernel.Application;
using OhmKernel.Contracts;

using Xunit;

namespace OhmKernel.Tests;

/// The questions a page asks the person: each waits until the person answers
/// it, its engine withdraws it or its page goes; a site's permission request
/// is answered from its Space's choices when they hold one; and a credential
/// passes to the engine without being kept, published or saved.
public sealed partial class BrowserContractsTests {
    private static readonly ScriptDialogQuestion Confirmation =
        new(JavaScriptDialogKind.Confirm, "Leave?", "", "https://example.com/");

    [Fact]
    public void ScreenSharingGoesOnToTheSystemsPickerUnlessBlockedAndIsNeverAllowedAhead() {
        var (app, engine, binding, page, _, _, space, _) = LivePage();
        using var disposal = app;
        var origin = new SiteOrigin("https", "meet.example", 443);
        var sharing = new PermissionQuestion(SitePermission.ScreenSharing, origin, origin);

        // Ask lets the request through to the system's own question, and Ohm asks nobody.
        var first = Guid.NewGuid();
        app.Report(engine, new PermissionRequested(first, page, sharing));
        Assert.Empty(app.Drain());
        Assert.Equal(new SettlePermission(first, Grants: true, Remembers: false), binding.Commands[^1]);

        // Nothing allows a site ahead of that question; a block refuses it.
        Assert.Equal(new InvalidSitePermissionGrant(SitePermission.ScreenSharing),
            Refusal(app, new DecideSitePermission(space, origin, SitePermission.ScreenSharing, null,
                SitePermissionDecision.GrantPersistently)));
        app.Send(new DecideSitePermission(space, origin, SitePermission.ScreenSharing, null, SitePermissionDecision.DenyPersistently));
        var second = Guid.NewGuid();
        app.Report(engine, new PermissionRequested(second, page, sharing));
        Assert.Empty(app.Drain());
        Assert.Equal(new SettlePermission(second, Grants: false, Remembers: true), binding.Commands[^1]);
    }

    /// An answer the Space isn't asked to remember answers the same site's
    /// same request again in the document that asked, and nothing else.
    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public void AnUnrememberedAnswerHoldsForTheDocumentThatAskedAndNothingElse(bool grants) {
        var session = TwoSpaceSession();
        session["spaces"]![0]!["accessPolicy"] = "deviceOwnerAuthentication";
        var (app, engine, binding, workspace, window) = PageHost(session);
        using var disposal = app;
        var space = app.Workspace(workspace).Current.Spaces.First().Id;
        Unlock(app.Send, workspace, space);
        var (_, page) = LiveTab(app, engine, workspace, window, space);
        var (_, otherTab) = LiveTab(app, engine, workspace, window, space);
        void Commits(bool sameDocument) => app.Report(engine, new NavigationCommitted(page, "https://maps.example/", sameDocument));
        Commits(sameDocument: false);
        var (site, frame) = (new SiteOrigin("https", "maps.example", 443), new SiteOrigin("https", "ads.example", 443));
        var location = new PermissionQuestion(SitePermission.Location, site, site);

        // Asks the person, or answers with what the engine heard.
        bool? Requests(Guid asking, PermissionQuestion question, out Guid prompt) {
            prompt = Guid.NewGuid();
            app.Drain();
            app.Report(engine, new PermissionRequested(prompt, asking, question));
            if (app.Drain().OfType<PermissionAsked>().Any()) return null;
            var settled = Assert.IsType<SettlePermission>(binding.Commands[^1]);
            Assert.Equal((prompt, false), (settled.PromptId, settled.Remembers));
            return settled.Grants;
        }
        void Answers() {
            Assert.Null(Requests(page, location, out var prompt));
            app.Send(new AnswerPermission(prompt, grants, Remembers: false));
            Assert.Equal(grants, Requests(page, location, out _));
        }

        // A request nobody answered holds nothing.
        Assert.Null(Requests(page, location, out var unanswered));
        app.Send(new LeavePermission(unanswered));
        Assert.Equal(new SettlePermission(unanswered, Grants: false, Remembers: false), binding.Commands[^1]);

        // The document keeps its answer as it moves within itself, and nothing saves it.
        Answers();
        Commits(sameDocument: true);
        Assert.Equal(grants, Requests(page, location, out _));
        Assert.True(app.Query(new SiteDecision(space, site, SitePermission.Location, Detail: null)).Decision.Asks);

        // Another tab, permission, site or frame of another site asks for itself.
        Assert.Null(Requests(otherTab, location, out _));
        Assert.Null(Requests(page, location with { Permission = SitePermission.Camera }, out _));
        Assert.Null(Requests(page, location with { Origin = frame }, out _));
        Assert.Null(Requests(page, location with { TopLevelOrigin = frame }, out _));

        // A reload shows another document, which asks again, even for an
        // answer to a question the document before it asked.
        Assert.Null(Requests(page, location with { Permission = SitePermission.Microphone }, out var late));
        Commits(sameDocument: false);
        app.Send(new AnswerPermission(late, grants, Remembers: false));
        Assert.Null(Requests(page, location with { Permission = SitePermission.Microphone }, out _));

        // So does a site whose Space was given a choice and lost it, or locked.
        Answers();
        app.Send(new DecideSitePermission(space, site, SitePermission.Location, null, SitePermissionDecision.DenyPersistently));
        app.Send(new DecideSitePermission(space, site, SitePermission.Location, null, SitePermissionDecision.Ask));
        Answers();
        app.Send(new LockSpace(space));
        Unlock(app.Send, workspace, space);
        Assert.Null(Requests(page, location, out _));
    }

    /// Chromium counts each refusal it isn't asked to remember and saves a
    /// block after a few, so the core repeats an Allow to it but asks the
    /// person rather than refuse again.
    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public void ARefusalIsNeverRepeatedToAnEngineThatCountsThem(bool grants) {
        var (app, engine, _, workspace, window) = PageHost(TwoSpaceSession(), engineKind: EngineKind.Chromium);
        using var disposal = app;
        var (_, page) = LiveTab(app, engine, workspace, window, app.Workspace(workspace).Current.Spaces.First().Id);
        var site = new SiteOrigin("https", "maps.example", 443);
        bool Asks(out Guid prompt) {
            prompt = Guid.NewGuid();
            app.Drain();
            app.Report(engine, new PermissionRequested(prompt, page, new(SitePermission.Location, site, site)));
            return app.Drain().OfType<PermissionAsked>().Any();
        }
        Assert.True(Asks(out var first));
        app.Send(new AnswerPermission(first, grants, Remembers: false));
        Assert.Equal(!grants, Asks(out _));
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public void ACredentialPassesToTheEngineAndIsNeverKeptPublishedOrSaved(bool opensNativeVault) {
        const string secret = "correct-horse-7f3a9c";
        using var directory = new StorageDirectory();
        var fixture = SavedSession();
        var published = new List<Change>();
        var binding = new RecordingEngine();
        var platform = opensNativeVault ? DevicePlatform.Windows : DevicePlatform.Desktop;
        using (var app = new OhmApp(new AppConfiguration(directory.Path, platform))) {
            published.AddRange(app.Send(Adoption(fixture.Document["session"]!.AsObject())));
            var (workspace, opened) = TestWorkspaces.OpenStored(app);
            published.AddRange(opened);
            var engineKind = opensNativeVault ? EngineKind.Chromium : EngineKind.WebKit;
            var engine = app.RegisterEngine(new EngineRegistration(engineKind, EngineCapability.Required, IsDefault: true),
                binding.Run);
            var (window, page, prompt) = (Guid.NewGuid(), Guid.NewGuid(), Guid.NewGuid());
            published.AddRange(app.Send(new OpenWindow(window, workspace, Saved: true, null, null, [], RestoresTabs: true)));
            published.AddRange(app.Send(new OpenPage(page, workspace, fixture.Space, fixture.Tab, window)));
            app.Report(engine, new PageCreated(page));
            var hosted = opensNativeVault ? app.OpenHostedLogins(window, directory.Path) : default;
            using var hostedPage = hosted.Page;
            using var hostedAuthentication = hosted.HttpAuthentication;
            app.Report(engine, new AuthenticationChallenged(prompt, page,
                new("https://intranet.example/", "intranet.example", 443, "Staff", AuthenticationScheme.Digest, IsProxy: false,
                    PreviousFailures: 1)));
            var prompts = app.Drain();
            Assert.Contains(prompts, change => change is AuthenticationAsked asked && asked.PromptId == prompt);
            published.AddRange(prompts);

            var credential = new AuthenticationCredential("paul", secret);
            var answer = new AnswerAuthentication(prompt, credential);
            published.AddRange(opensNativeVault ? app.Send(new AnswerWindowPrompt(window, answer)) : app.Send(answer));
            Assert.Equal(new SettleAuthentication(prompt, credential), binding.Commands[^1]);
            Assert.DoesNotContain(secret, binding.Commands[^1].ToString());
            published.AddRange(app.Drain());
        }
        // Closing the core saved whatever was still pending.

        // Nothing published carries it, and nothing the core saved holds it in any encoding.
        Assert.DoesNotContain(published, change => change.ToString().Contains(secret, StringComparison.Ordinal));
        foreach (var file in Directory.EnumerateFiles(directory.Path, "*", SearchOption.AllDirectories)) {
            var bytes = File.ReadAllBytes(file);
            foreach (var encoding in new Encoding[] { Encoding.UTF8, Encoding.Unicode, Encoding.BigEndianUnicode })
                Assert.True(bytes.AsSpan().IndexOf(encoding.GetBytes(secret)) < 0, $"{Path.GetFileName(file)} holds the credential.");
        }
    }
}

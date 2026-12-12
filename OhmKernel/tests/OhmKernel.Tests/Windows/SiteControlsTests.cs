using System.Reflection;

using OhmKernel.Application;
using OhmKernel.Contracts;

using Xunit;

namespace OhmKernel.Tests;

/// Site Controls reads and acts for the document its window shows.
public sealed partial class BrowserContractsTests {
    #region Actions - Access

    /// Refuses every previously offered mutation after a same-site reload or a cross-site navigation.
    [Theory]
    [InlineData("https://news.example/next")]
    [InlineData("https://other.example/")]
    public void ANewDocumentRefusesTheOldPanelsActions(string next) {
        using var host = new SiteControlsHost();
        var answer = host.Read();
        var origin = Assert.IsType<SiteOrigin>(answer.Target.Origin);
        var context = host.Context;
        var menu = host.App.Query(answer.Permissions.Single(row => row.Permission == SitePermission.Camera).Menu);
        var choice = menu.Rows.OfType<MenuActionRow>().Select(row => row.Choice)
            .OfType<SiteControlPermissionChoice>().Single(row => row.Choice.Action == SitePermissionMenuAction.Allow);
        var issued = host.Binding.Commands.Count;

        var changes = host.Navigate(next);
        var published = changes.OfType<PageChanged>().Last().Page.SiteControlDocument;
        Assert.Equal(answer.Target.Documents + 1, Assert.IsType<SiteControlDocument>(published).Revision);
        Intent[] oldActions = [
            new AllowPagePopups(Target: answer.Target),
            new SetPageBlocking(Target: answer.Target, Blocks: false),
            new AcceptSiteControl(Target: answer.Target),
            new CopySiteControlLink(Target: answer.Target),
            new PerformSiteControlAction(SiteControlAction.CopyLink, context, answer.Target),
            answer.DataActions[0].Request with { RequestId = Guid.NewGuid() },
            new ChooseMenuEntry(Choice: choice, Context: context)
        ];
        foreach (var action in oldActions) Assert.IsType<UnknownPage>(Refusal(host.App, action));
        Assert.Equal(issued, host.Binding.Commands.Count);
        Assert.Empty(host.App.Drain());
        Assert.True(host.App.Query(new ContentBlockingApplies(SpaceId: host.Space, Origin: origin)));
        Assert.False(host.App.Query(new SiteDecision(SpaceId: host.Space, Origin: origin, Permission: SitePermission.Popups,
            Detail: null)).Decision.Grants);
    }

    /// Changing the origin or window on an otherwise current target cannot write a saved choice.
    [Fact]
    public void AForeignTargetCannotChangeTheCurrentSitesRules() {
        using var host = new SiteControlsHost();
        var target = host.Read().Target;
        var foreign = host.OtherWindow();
        Assert.IsType<UnknownPage>(Assert.Throws<Rejected>(() => host.App.Query(host.Question with { WindowId = foreign })).Rejection);
        Assert.IsType<UnknownPage>(Refusal(host.App, new SetPageBlocking(Target: target with { WindowId = foreign }, Blocks: false)));
        var otherSite = new SiteOrigin(Scheme: "https", Host: "other.example", Port: 443);
        Assert.IsType<UnknownPage>(Refusal(host.App, new AllowPagePopups(Target: target with { Origin = otherSite })));
        Assert.Empty(host.App.Query(new GetSiteContentBlocking()));
        Assert.False(host.App.Query(new SiteDecision(SpaceId: host.Space, Origin: otherSite, Permission: SitePermission.Popups,
            Detail: null)).Decision.Grants);
    }

    /// An otherwise current target cannot apply a permission decision absent from its menu.
    [Fact]
    public void ATargetRefusesPermissionChoicesItsMenuDidNotOffer() {
        using var host = new SiteControlsHost(platform: DevicePlatform.Desktop);
        var answer = host.Read();
        var screenSharing = answer.Permissions.Single(row => row.Permission == SitePermission.ScreenSharing);
        var choices = host.App.Query(screenSharing.Menu).Rows.OfType<MenuActionRow>().Select(row => row.Choice)
            .OfType<SiteControlPermissionChoice>().ToArray();
        Assert.DoesNotContain(choices, row => row.Choice.Action == SitePermissionMenuAction.Allow);
        var offered = choices.First();
        var forged = offered with { Choice = offered.Choice with { Action = SitePermissionMenuAction.Allow } };
        var issued = host.Binding.Commands.Count;

        Assert.IsType<UnknownPage>(Refusal(host.App, new ChooseMenuEntry(Choice: forged, Context: host.Context)));
        Assert.Equal(issued, host.Binding.Commands.Count);
        Assert.Empty(host.App.Drain());
        Assert.False(host.App.Query(new SiteDecision(SpaceId: host.Space, Origin: answer.Target.Origin!,
            Permission: SitePermission.ScreenSharing, Detail: null)).Decision.Grants);
    }

    /// Only a departing, allowed page can use the automatic player.
    [Fact]
    public void WindowsFloatsDepartingTabsOnlyWithSiteAndAppPermission() {
        using var host = new SiteControlsHost(hostsTab: true);
        var panel = host.Read();
        var permission = Assert.Single(panel.Permissions, row => row.Permission == SitePermission.AutomaticPictureInPicture);
        var choices = host.App.Query(permission.Menu).Rows.OfType<MenuActionRow>().Select(row => row.Choice)
            .OfType<SiteControlPermissionChoice>().ToArray();
        Assert.DoesNotContain(choices, row => row.Choice.Action == SitePermissionMenuAction.Allow);
        var block = choices.Single(row => row.Choice.Action == SitePermissionMenuAction.Block);
        var departure = new PictureInPictureOnTabDeparture(host.Window, [host.Page]);
        var tab = host.App.Pages.Hosted(host.Page)!.TabId;

        Assert.Contains(panel.Permissions, row => row.Permission == SitePermission.ScreenSharing);
        Assert.Empty(host.App.Query(departure).PageIds);

        host.App.Send(new ShowTab(host.Window, host.Space, null));
        Assert.Equal(host.Page, Assert.Single(host.App.Query(departure).PageIds));
        Assert.False(host.App.Query(departure).IncludesMuted);

        host.App.Send(new SetAppPreferences(host.Workspace, AppPreferences.Default with { FloatsMutedVideo = true }));
        Assert.True(host.App.Query(departure).IncludesMuted);
        host.App.Send(new SetAppPreferences(host.Workspace, AppPreferences.Default with { AutomaticallyEntersPictureInPicture = false }));
        Assert.Empty(host.App.Query(departure).PageIds);

        host.App.Send(new SetAppPreferences(host.Workspace, AppPreferences.Default));
        host.App.Send(new ShowTab(host.Window, host.Space, tab));
        host.App.Send(new ChooseMenuEntry(Choice: block, Context: host.Context));
        host.App.Send(new ShowTab(host.Window, host.Space, null));
        Assert.Empty(host.App.Query(departure).PageIds);
    }

    /// Shares the cleaned address of the page identified by the panel in its owning window.
    [Fact]
    public void WindowsSiteControlsShareTheCurrentCleanedLink() {
        using var host = new SiteControlsHost();
        host.Navigate("https://news.example/?utm_source=fixture");
        var panel = host.Read();
        var share = Assert.Single(panel.Actions, row => row.Action == SiteControlAction.Share);
        Assert.True(share.IsAvailable);

        var requested = Assert.Single(host.App.Send(new PerformSiteControlAction(share.Action, host.Context, panel.Target))
            .OfType<PlatformActionRequested>());
        Assert.Equal(host.Window, requested.WindowId);
        var page = Assert.IsType<ShareHostPage>(requested.Action);
        Assert.Equal(host.Page, page.PageId);
        Assert.Equal("https://news.example/", page.Link.CleanedUrl);
    }

    /// The current panel clears only its page's host and profile.
    [Fact]
    public void ClearingPageSiteDataUsesThePagesProfileAndHost() {
        using var host = new SiteControlsHost();
        var profile = host.App.Workspace(host.Workspace).Current.Spaces.Single(space => space.Id == host.Space).ProfileId;
        var request = host.Read().DataActions.First().Request with { RequestId = Guid.NewGuid() };

        host.App.Send(request);

        var erase = Assert.Single(host.Binding.Commands.OfType<EraseSiteData>());
        Assert.Equal(profile, erase.ProfileId);
        Assert.Equal("news.example", Assert.Single(erase.Hosts));
        Assert.Equal(request.Category, Assert.Single(erase.Categories));
        Assert.False(erase.Ephemeral);
    }

    /// A replacement page, a locked Space, and a deleting Space cannot use the old panel.
    [Fact]
    public void UnavailablePagesCannotBeReadOrChanged() {
        using var host = new SiteControlsHost();
        var target = host.Read().Target;
        var guarded = host.App.Send(new SetSpaceAccess(WorkspaceId: host.Workspace, SpaceId: host.Space,
            Policy: SpaceAccessPolicy.DeviceOwnerAuthentication));
        Refreshes<SpaceSettingsChanged>(guarded);
        host.RefusesReading();
        Assert.IsType<UnknownPage>(Refusal(host.App, new AllowPagePopups(Target: target)));

        var request = Guid.NewGuid();
        host.App.Send(new BeginUnlockingSpace(WorkspaceId: host.Workspace, SpaceId: host.Space, RequestId: request));
        var unlocked = host.App.Send(new FinishUnlockingSpace(SpaceId: host.Space, RequestId: request, Authenticated: true));
        Refreshes<SpaceLockChanged>(unlocked);
        Assert.NotNull(host.App.Query(host.Question));

        var deleting = host.App.Send(new BeginDeletingSpace(WorkspaceId: host.Workspace, WindowId: host.Window,
            SpaceId: host.Space, OperationId: Guid.NewGuid()));
        Refreshes<WorkspaceChanged>(deleting);
        host.RefusesReading();
        Assert.IsType<UnknownPage>(Refusal(host.App, new SetPageBlocking(Target: target, Blocks: false)));
    }

    #endregion

    #region Actions - Readings and refreshes

    [Fact]
    public void APageScopedPanelUsesItsOwningWindowAndRefusesALockedSpace() {
        using var host = new SiteControlsHost(platform: DevicePlatform.Desktop);
        var question = new PageSiteControls(host.Page, HasCertificate: false);
        Assert.Equal(host.Read().Target, host.App.Query(question).Target);

        host.App.Send(new SetSpaceAccess(host.Workspace, host.Space, SpaceAccessPolicy.DeviceOwnerAuthentication));

        Assert.IsType<UnknownPage>(Assert.Throws<Rejected>(() => host.App.Query(question)).Rejection);
    }

    /// Apple surfaces receive their existing page state without a Site Controls document.
    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public void ApplePlatformsPublishNoSiteControlsDocument(bool mobile) {
        using var host = new SiteControlsHost(platform: mobile ? DevicePlatform.Mobile : DevicePlatform.Desktop);
        var changes = host.Navigate("https://other.example/");

        Assert.NotEmpty(changes.OfType<PageChanged>());
        Assert.All(changes.OfType<PageChanged>(), change => Assert.Null(change.Page.SiteControlDocument));
    }

    /// Windows reads the stored order and lists the actions its engine offers.
    [Fact]
    public void SiteControlsReadsTheDevicesEditableActionOrder() {
        using var host = new SiteControlsHost();
        var defaults = host.Read();
        Assert.Contains(defaults.Actions, row => row.Action == SiteControlAction.Share);
        Assert.DoesNotContain(defaults.Navigation.ActionList.Editor.SelectMany(section => section.Actions),
            row => row.Action == SiteControlAction.ShowTranslationControls);

        var moved = host.App.Send(new MoveSiteControlTopAction(SiteControlAction.ShowQRCode, 0));
        Refreshes<SiteControlTopActionsChanged>(moved);
        var revised = host.Read();
        Assert.Equal(SiteControlAction.ShowQRCode, revised.Actions[0].Action);
        Assert.DoesNotContain(revised.Navigation.ActionList.More.SelectMany(section => section.Actions),
            row => row.Action == SiteControlAction.ShowQRCode);
        host.App.Send(new ResetSiteControlTopActions());
        Assert.Equal(defaults.Actions, host.Read().Actions);
    }

    /// The Space menu stays bound to the document and an available Space of its workspace.
    [Fact]
    public void TheSpaceMenuOpensAQuickWindowForTheAcceptedDocument() {
        using var host = new SiteControlsHost(hostsTab: true);
        var menu = Assert.IsType<SiteControlSpaceMenu>(host.Read().Navigation.Space?.Menu);
        var row = Assert.Single(host.App.Query(menu).Rows.OfType<MenuActionRow>());
        var choice = Assert.IsType<SiteControlSpaceChoice>(row.Choice);
        var changes = host.App.Send(new ChooseMenuEntry(choice, host.Context));
        Assert.Equal(new OpenQuickWindow(choice.SpaceId, "https://news.example/"),
            Assert.Single(changes.OfType<PlatformActionRequested>()).Action);

        host.Navigate("https://news.example/next");
        Assert.Empty(host.App.Query(menu).Rows);
        Assert.Empty(host.App.Send(new ChooseMenuEntry(choice, host.Context)).OfType<PlatformActionRequested>());
    }

    /// One Space's Site Controls shows the downloads of its profile, newest first.
    [Fact]
    public void SiteControlsDoesNotReturnAnotherProfilesDownloads() {
        using var host = new SiteControlsHost();
        var profile = host.App.Pages.Hosted(host.Page)!.ProfileId;
        var otherProfile = Guid.NewGuid();
        var now = DateTimeOffset.UtcNow;
        for (int index = 0; index < 7; index++)
            host.App.Send(new BeginDownload(Guid.NewGuid(), profile, $"item-{index}.txt", now.AddSeconds(index), IsAcknowledged: false));
        var foreign = Guid.NewGuid();
        host.App.Send(new BeginDownload(foreign, otherProfile, "other.txt", now.AddSeconds(8), IsAcknowledged: false));

        var downloads = host.Read().Navigation.Downloads;
        Assert.Equal(Enumerable.Range(1, 6).Reverse().Select(index => $"item-{index}.txt"),
            downloads.Recent.Select(download => download.Filename));
        Assert.DoesNotContain(downloads.Recent, download => download.Id == foreign);
    }

    /// The first panel answer is complete and tracks real ledger and document changes.
    [Fact]
    public void ThePanelReadsSavedChoicesAndUpdatesFromTheirOwners() {
        using var host = new SiteControlsHost();
        var target = host.Read().Target;
        var origin = Assert.IsType<SiteOrigin>(target.Origin);
        var grant = host.App.Send(new DecideSitePermission(SpaceId: host.Space, Origin: origin, Permission: SitePermission.Camera,
            Detail: null, Decision: SitePermissionDecision.GrantPersistently));
        Refreshes<SitePermissionsChanged>(grant);
        Assert.Equal(new SiteControlDecisionTitle(Decision: SitePermissionDecision.GrantPersistently),
            host.Read().Permissions.Single(row => row.Permission == SitePermission.Camera).Selection);

        var allows = host.App.Send(new AllowPagePopups(Target: target));
        Refreshes<SitePermissionsChanged>(allows);
        Assert.True(host.App.Query(new SiteDecision(SpaceId: host.Space, Origin: origin, Permission: SitePermission.Popups,
            Detail: null)).Decision.Grants);
        var blocks = host.App.Send(new SetPageBlocking(Target: target, Blocks: false));
        Refreshes<SiteContentBlockingChanged>(blocks);
        Assert.False(Assert.IsType<SiteBlockingReading>(host.Read().Blocking).Switch.IsOn);
        var level = host.App.Send(new SetContentBlockingLevel(Level: ContentBlockingLevel.Off));
        Refreshes<FilterListsChanged>(level);
        Assert.Null(host.Read().Blocking);

        var reported = host.Navigate("https://news.example/next");
        Refreshes<PageChanged>(reported);
        Assert.NotEqual(target.Documents, host.Read().Target.Documents);
        var released = host.App.Send(new ReleasePage(PageId: host.Page, KeepsState: false));
        Refreshes<PageRemoved>(released);
        host.RefusesReading();
    }

    /// The panel follows its window and nothing remains to read when it closes.
    [Fact]
    public void SiteControlsFollowTheShownSpaceAndWindowLifetime() {
        using var host = new SiteControlsHost();
        var other = host.App.Workspace(host.Workspace).Current.Spaces.First(space => space.Id != host.Space).Id;
        Refreshes<WindowChanged>(host.App.Send(new ShowSpace(WindowId: host.Window, SpaceId: other)));
        host.RefusesReading();
        host.App.Send(new ShowSpace(WindowId: host.Window, SpaceId: host.Space));
        Assert.NotNull(host.App.Query(host.Question));
        Refreshes<WindowClosed>(host.App.Send(new CloseWindow(WindowId: host.Window)));
        host.RefusesReading();
    }

    /// A registered store page can offer an install only as long as its engine is reachable.
    [Fact]
    public void AListingOfferFollowsTheRegisteredEngine() {
        using var host = new SiteControlsHost();
        host.Navigate("https://chromewebstore.google.com/detail/notes/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/reviews");
        Assert.NotNull(host.Read().Install);
        host.App.UnregisterEngine(host.Engine);
        Refreshes<EnginesChanged>(host.App.Drain());
        host.RefusesReading();
    }

    /// A same-document move changes the listing without changing the page's action target.
    [Fact]
    public void ASameDocumentListingMoveMakesTheOldOfferMismatch() {
        using var host = new SiteControlsHost();
        const string firstAddress = "https://chromewebstore.google.com/detail/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
        const string nextAddress = "https://chromewebstore.google.com/detail/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb";

        host.Navigate(firstAddress);
        var first = Assert.IsType<StoreListingInstall>(host.Read().Install);
        host.App.Report(host.Engine, new NavigationCommitted(PageId: host.Page, Url: nextAddress, SameDocument: true));
        var published = Assert.Single(host.App.Drain().OfType<PageChanged>()).Page.SiteControlDocument;
        var next = Assert.IsType<StoreListingInstall>(host.Read().Install);

        Assert.Equal(first.Target, next.Target);
        Assert.NotEqual(first.ExtensionId, next.ExtensionId);
        Assert.Equal(next.ExtensionId, published!.ListingExtensionId);
        Assert.NotEqual(first.ExtensionId, published.ListingExtensionId);
    }

    /// A single classifier serves the lock and the panel from the same reading.
    [Fact]
    public void ConnectionReadingsAgreeAndOnlyOfferAReportedCertificate() {
        using var host = new SiteControlsHost();
        var changed = host.Navigate("https://news.example/");
        var document = Assert.IsType<SiteControlDocument>(changed.OfType<PageChanged>().Last().Page.SiteControlDocument);
        var answer = host.Read();
        var unconfirmed = document.WithoutCertificate;
        Assert.Equal(unconfirmed, answer.Connection);
        Assert.Equal(unconfirmed.Title, unconfirmed.AddressTitle);
        Assert.Equal(unconfirmed.Symbol, unconfirmed.AddressSymbol);
        Assert.Null(unconfirmed.ReviewTitle);
        Assert.Null(unconfirmed.Tone);

        var verified = host.App.Query(host.Question with { HasCertificate = true })!.Connection;
        Assert.Equal(document.WithCertificate, verified);
        Assert.Equal(StatusTone.Success, verified.Tone);
        Assert.NotNull(verified.ReviewTitle);
        host.Navigate("http://news.example/");
        Assert.True(host.Read().Connection.IsHazardous);
        host.Navigate("about:blank");
        Assert.Null(host.Read().Connection.OriginName);
    }

    /// A failure that replaced the page invalidates the panel through the next pending load.
    [Fact]
    public void AReplacementErrorRefusesOldSiteActionsWithoutChangingTheBrowsingDocument() {
        using var host = new SiteControlsHost();
        var old = host.Read().Target;
        var page = host.App.Pages.Hosted(host.Page)!;
        var browsingRevision = page.Documents;
        var browsingAddress = page.DocumentAddress;
        const string failedAddress = "https://nowhere.example/";

        host.App.Report(host.Engine, new NavigationFailed(PageId: host.Page, Failure: new PageFailure(
            Error: NavigationError.CannotFindServer, Url: failedAddress, ReplacedDocument: true, Domain: "net", Code: -105)));
        var published = host.App.Drain().OfType<PageChanged>().Last().Page.SiteControlDocument;
        var error = host.App.Query(host.Question with { HasCertificate = true });

        Assert.True(published!.IsErrorPage);
        Assert.Equal(old.Documents + 1, published.Revision);
        Assert.Equal(published.Revision, error.Target.Documents);
        Assert.Null(error.Target.Origin);
        Assert.Equal(published.WithCertificate, error.Connection);
        Assert.Null(error.Connection.Tone);
        Assert.Null(error.Connection.ReviewTitle);
        Assert.Null(error.Host);
        Assert.Null(error.Blocking);
        Assert.Empty(error.Permissions);
        Assert.Empty(error.Actions);
        Assert.Empty(error.DataActions);
        Assert.Null(error.Install);
        Assert.False(error.ShowsExtensions);
        Assert.Equal(browsingRevision, page.Documents);
        Assert.Equal(browsingAddress, page.DocumentAddress);
        Assert.IsType<UnknownPage>(Refusal(host.App, new SetPageBlocking(Target: old, Blocks: false)));
        Assert.IsType<UnknownPage>(Refusal(host.App, new AllowPagePopups(Target: old)));

        host.App.Send(new Navigate(PageId: host.Page, Input: failedAddress));
        Assert.Null(host.Read().Target.Origin);
        Assert.IsType<UnknownPage>(Refusal(host.App, new SetPageBlocking(Target: old, Blocks: false)));

        host.Navigate("https://news.example/");
        Assert.Equal(old.Origin, host.Read().Target.Origin);
        Assert.IsType<UnknownPage>(Refusal(host.App, new SetPageBlocking(Target: old, Blocks: false)));
    }

    /// An HTTPS replacement failure revokes the old target before its HTTP retry can commit.
    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public void AReplacementErrorRevokesTheTargetEvenWhenHttpsRetriesOverHttp(bool commits) {
        using var host = new SiteControlsHost();
        var old = host.Read().Target;
        var page = host.App.Pages.Hosted(host.Page)!;
        var revision = page.Documents;
        const string https = "https://retry.example/";
        const string http = "http://retry.example";

        host.App.Send(new Navigate(PageId: host.Page, Input: "retry.example"));
        host.App.Report(host.Engine, new NavigationFailed(PageId: host.Page, Failure: new PageFailure(
            Error: NavigationError.SecureConnectionFailed, Url: https, ReplacedDocument: true, Domain: "net", Code: -113)));
        var published = host.App.Drain().OfType<PageChanged>().Last().Page;

        Assert.Equal(new LoadPage(PageId: host.Page, Url: http), host.Binding.Commands[^1]);
        Assert.Null(published.Live.Failure);
        Assert.Equal(revision, page.Documents);
        Assert.Equal(old.Documents + 1, published.SiteControlDocument!.Revision);
        Assert.Null(published.SiteControlDocument.Origin);
        Assert.Null(host.Read().Target.Origin);
        Assert.IsType<UnknownPage>(Refusal(host.App, new SetPageBlocking(Target: old, Blocks: false)));
        Assert.IsType<UnknownPage>(Refusal(host.App, new AllowPagePopups(Target: old)));

        if (commits) host.Navigate(http);
        else host.ReportSnapshot(https);
        Assert.Equal(revision + (commits ? 1 : 0), page.Documents);
        Assert.Equal(commits ? new WebAddress(http).Origin : null, host.Read().Target.Origin);
        Assert.IsType<UnknownPage>(Refusal(host.App, new SetPageBlocking(Target: old, Blocks: false)));
        Assert.IsType<UnknownPage>(Refusal(host.App, new AllowPagePopups(Target: old)));
    }

    /// A different origin never inherits the last snapshot's connection or certificate.
    [Theory]
    [InlineData("https://news.example/", "http://other.example/", false)]
    [InlineData("http://news.example/", "https://other.example/", true)]
    [InlineData("https://news.example/", "https://other.example/", true)]
    public void ACommittedOriginWaitsForItsOwnSecuritySnapshot(string from, string to, bool secure) {
        using var host = new SiteControlsHost();
        host.Navigate(from);
        host.App.Report(host.Engine, new NavigationCommitted(PageId: host.Page, Url: to, SameDocument: false));
        var published = Assert.Single(host.App.Drain().OfType<PageChanged>()).Page;
        var document = Assert.IsType<SiteControlDocument>(published.SiteControlDocument);
        var withCertificate = host.Question with { HasCertificate = true };
        var pending = host.App.Query(withCertificate).Connection;

        Assert.Equal(new WebAddress(to).Origin, document.Origin);
        Assert.Equal(document.WithCertificate, pending);
        Assert.Equal(document.WithoutCertificate, pending);
        Assert.Null(pending.Tone);
        Assert.False(pending.IsHazardous);
        Assert.Null(pending.ReviewTitle);

        var settled = Assert.Single(host.ReportSnapshot(to).OfType<PageChanged>()).Page.SiteControlDocument;
        var reading = host.App.Query(withCertificate).Connection;
        Assert.Equal(settled!.WithCertificate, reading);
        Assert.Same(secure ? StatusTone.Success : StatusTone.Warning, reading.Tone);
    }

    /// Even a reload at the same address waits for the new document's security judgement.
    [Theory]
    [InlineData("https://news.example/")]
    [InlineData("https://news.example/next")]
    public void AFullSameOriginNavigationWaitsForItsOwnSecuritySnapshot(string address) {
        using var host = new SiteControlsHost();
        var withCertificate = host.Question with { HasCertificate = true };
        Assert.NotNull(host.App.Query(withCertificate).Connection.ReviewTitle);

        host.App.Report(host.Engine, new NavigationCommitted(PageId: host.Page, Url: address, SameDocument: false));
        var pending = Assert.Single(host.App.Drain().OfType<PageChanged>()).Page.SiteControlDocument!;
        Assert.Equal(pending.WithCertificate, pending.WithoutCertificate);
        Assert.Null(pending.WithCertificate.Tone);
        Assert.Null(pending.WithCertificate.ReviewTitle);
        Assert.Equal(pending.WithCertificate, host.App.Query(withCertificate).Connection);

        var insecure = PageSecurityFacts.Unknown with { CryptographicScheme = true, ConnectionJudged = true, EngineWarns = true };
        var judged = Assert.Single(host.ReportSnapshot(address, security: insecure).OfType<PageChanged>()).Page.SiteControlDocument!;
        Assert.Equal(judged.WithCertificate, judged.WithoutCertificate);
        Assert.Same(StatusTone.Warning, judged.WithCertificate.Tone);
        Assert.Null(judged.WithCertificate.ReviewTitle);
        Assert.Equal(judged.WithCertificate, host.App.Query(withCertificate).Connection);
    }

    /// Filters page-supplied text consistently without changing the underlying origin used by the ledger.
    [Fact]
    public void SiteControlsBoundAndFilterTheTitleAndPopupHost() {
        using var host = new SiteControlsHost();
        host.Navigate("https://news.example/", "A\n\u202e\u2066\u2028\u2029" + new string('z', 400));
        var answer = host.Read();
        var heading = Assert.IsType<SettingsLiteralText>(answer.Heading).Text;
        Assert.Equal('A', heading[0]);
        Assert.All(heading[1..], letter => Assert.Equal('z', letter));
        Assert.InRange(heading.Length, 2, 256);
        Assert.Equal("news.example", answer.Target.Origin?.Host);

        var origin = new SiteOrigin(Scheme: "https", Host: new string('a', 390) + "\u200e\u0007\u2028\u2029.example.org", Port: 8443);
        var notice = host.App.Query(new PopupPresentation(Status: BlockedPopupStatus.Blocked, Origin: origin));
        var shown = Assert.IsType<SettingsLiteralText>(notice.Guidance).Text;
        Assert.Equal(shown, Assert.IsType<SiteControlNamedText>(notice.AllowAccessibilityTitle).Argument);
        Assert.Equal("…" + new string('a', 243) + ".example.org", shown);
        Assert.EndsWith("\u200e\u0007\u2028\u2029.example.org", origin.Host);
        var reading = SiteConnectionReading.Classify(security: null, origin: origin, hasCertificate: false);
        Assert.StartsWith("https://…", reading.OriginName);
        Assert.EndsWith(".example.org:8443", reading.OriginName);
        Assert.Equal(256, reading.OriginName!.Length);
    }

    /// Recognizes listing paths, including their review/support subpages, while excluding unrelated paths and IDs.
    [Theory]
    [InlineData("https://chromewebstore.google.com/detail/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")]
    [InlineData("https://chromewebstore.google.com/detail/name/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/reviews", "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")]
    [InlineData("https://chromewebstore.google.com/detail/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/support", "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")]
    [InlineData("https://chromewebstore.google.com/other/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", null)]
    [InlineData("https://chromewebstore.google.com/detail/name/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/reviews/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")]
    [InlineData("https://chromewebstore.google.com/detail/name/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/?x=1#reviews", "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")]
    [InlineData("https://chromewebstore.google.com/Detail/name/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", null)]
    [InlineData("https://chromewebstore.google.com/detail/name/AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA", null)]
    [InlineData("https://CHROMEWEBSTORE.GOOGLE.COM/detail/name/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")]
    [InlineData("http://chromewebstore.google.com/detail/name/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", null)]
    [InlineData("https://chromewebstore.google.com:444/detail/name/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", null)]
    [InlineData("https://chromewebstore.google.com:443/detail/name/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")]
    [InlineData("https://chromewebstore.google.com/detail/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb")]
    public void StoreListingsReadTheListingId(string address, string? extensionId) {
        using var app = new OhmApp();
        Assert.Equal(extensionId, app.Query(new StoreListingExtension(Address: address)).ExtensionId);
    }

    /// Confirms that the observed change is one that will refresh the held answer.
    private static void Refreshes<TChange>(IReadOnlyList<Change> changes) where TChange : Change {
        Assert.Contains(changes, change => change is TChange);
        Assert.Contains(typeof(TChange), typeof(SiteControls).GetCustomAttribute<RefreshedByAttribute>()!.Changes);
    }

    #endregion

    /// A workspace hosting one open page, on Windows by default.
    private sealed class SiteControlsHost : IDisposable {
        #region Variables

        internal OhmApp App { get; }
        internal Engine Engine { get; }
        internal RecordingEngine Binding { get; }
        internal Guid Workspace { get; }
        internal Guid Window { get; }
        internal Guid Space { get; }
        internal Guid Page { get; }
        internal SiteControls Question => new(WindowId: Window, PageId: Page, HasCertificate: false);
        internal CommandContext Context => new(WindowId: Window, PageId: Page, LayoutDirection: InterfaceLayoutDirection.LeftToRight);

        #endregion

        #region Constructors

        internal SiteControlsHost(DevicePlatform? platform = null, bool hostsTab = false) {
            App = new OhmApp(new AppConfiguration(StorageDirectory: null, Platform: platform ?? DevicePlatform.Windows));
            Binding = new RecordingEngine();
            Engine = App.RegisterEngine(new EngineRegistration(Kind: EngineKind.Chromium,
                Capabilities: [.. EngineCapability.Required, EngineCapability.Popups, EngineCapability.ContentBlocking, EngineCapability.Extensions],
                IsDefault: true), Binding.Run);
            Workspace = TestWorkspaces.Open(App, TwoSpaceSession(), WorkspaceKind.Persistent);
            Space = App.Workspace(Workspace).Current.Spaces[0].Id;
            Window = Guid.NewGuid();
            Page = Guid.NewGuid();
            App.Send(new OpenWindow(WindowId: Window, WorkspaceId: Workspace, Saved: false, CopyingWindowId: null,
                ShowingSpaceId: Space, ShowingTabs: [], RestoresTabs: true));
            Guid? tab = null;
            if (hostsTab) {
                tab = Guid.NewGuid();
                App.Send(new OpenTab(Workspace, Window, Space, tab.Value, new TabContent(Address: "https://news.example/", View: null, Title: null),
                    TabPlacement.Current, AfterTabId: null, Shows: true));
            }
            App.Send(new OpenPage(PageId: Page, WorkspaceId: Workspace, SpaceId: Space, TabId: tab, WindowId: Window));
            App.Report(Engine, new PageCreated(PageId: Page));
            App.Drain();
            Navigate("https://news.example/");
        }

        #endregion

        #region Actions - Pages

        internal SiteControlsContent Read() => App.Query(Question);

        internal void RefusesReading() => Assert.IsType<UnknownPage>(Assert.Throws<Rejected>(() => App.Query(Question)).Rejection);

        internal IReadOnlyList<Change> Navigate(string address, string title = "News") {
            App.Report(Engine, new NavigationCommitted(PageId: Page, Url: address, SameDocument: false));
            return ReportSnapshot(address, title);
        }

        internal IReadOnlyList<Change> ReportSnapshot(string address, string title = "News", PageSecurityFacts? security = null) {
            bool secure = new WebAddress(address).Origin is { } origin && WebScheme.Named(origin.Scheme)?.IsSecure == true;
            App.Report(Engine, new PageStateChanged(PageId: Page, Snapshot: new PageSnapshot(
                Url: address, PendingUrl: null, Title: title, IsLoading: false,
                Security: security ?? PageSecurityFacts.Unknown with { CryptographicScheme = secure, ConnectionJudged = secure },
                Media: PageMediaActivity.None)));
            return App.Drain();
        }

        internal Guid OtherWindow() {
            var workspace = TestWorkspaces.Opened(App.Send(new OpenWorkspace(Kind: WorkspaceKind.Private, Seed: null)));
            var window = Guid.NewGuid();
            App.Send(new OpenWindow(WindowId: window, WorkspaceId: workspace, Saved: false, CopyingWindowId: null,
                ShowingSpaceId: null, ShowingTabs: [], RestoresTabs: true));
            return window;
        }

        public void Dispose() => App.Dispose();

        #endregion
    }
}

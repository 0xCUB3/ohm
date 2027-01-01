using OhmKernel.Application;
using OhmKernel.Contracts;
using OhmKernel.Domain;

using Xunit;

namespace OhmKernel.Tests;

/// Memory pressure and the device's live page budget unload hidden pages,
/// never one a window shows, one running media, one showing no
/// document yet or one whose tab keeps its page loaded, cleanup never archives a tab whose page runs media,
/// and a tab whose page was unloaded restores it only while the tab is still
/// open.
public sealed partial class BrowserContractsTests {
    #region Actions - Page residency

    /// A host on `platform`, the desktop by default, whose clock the test
    /// moves, on an engine that can bring pages back, with one window open
    /// over a saved session whose one tab keeps its page loaded.
    private static (OhmApp App, Engine Engine, RecordingEngine Binding, TestClock Clock, Guid Workspace, Guid Window, Guid Space,
        Guid KeptLoaded) ResidentHost(DevicePlatform? platform = null) {
        var clock = new TestClock(new DateTimeOffset(2026, 9, 26, 12, 0, 0, TimeSpan.Zero));
        var app = new OhmApp(new AppConfiguration(null, platform ?? DevicePlatform.Desktop), clock, new TestIds());
        var binding = new RecordingEngine();
        var engine = app.RegisterEngine(new EngineRegistration(EngineKind.Chromium,
            [.. EngineCapability.Required, EngineCapability.PageResidency], IsDefault: true), binding.Run);
        var fixture = SavedSession();
        var workspace = TestWorkspaces.Open(app, fixture.Document["session"]!);
        var window = Guid.NewGuid();
        app.Send(new OpenWindow(window, workspace, Saved: false, null, null, [], RestoresTabs: true));
        return (app, engine, binding, clock, workspace, window, fixture.Space, fixture.Tab);
    }

    /// A new open tab at `address` with a live page showing it, unless
    /// `blank`, which the window shows, a minute after the last one.
    private static (Guid Tab, Guid Page) ShowNewTab(OhmApp app, Engine engine, TestClock clock, Guid workspace, Guid window,
        Guid space, string address, bool blank = false) {
        clock.Now += TimeSpan.FromMinutes(1);
        var (tab, page) = (Guid.NewGuid(), Guid.NewGuid());
        app.Send(new OpenTab(workspace, window, space, tab, new TabContent(address, null, "Page"), TabPlacement.Current, null,
            Shows: true));
        app.Send(new OpenPage(page, workspace, space, tab, window));
        app.Report(engine, new PageCreated(page));
        if (!blank) app.Report(engine, new PageStateChanged(page, Showing(address)));
        app.Send(new ShowTab(window, space, tab));
        return (tab, page);
    }

    private static IEnumerable<Guid> Unloaded(IReadOnlyList<Change> changes) => changes.OfType<PageUnloaded>().Select(unloaded => unloaded.PageId);

    /// The pages the core asked the engine to close keeping their state.
    private static HashSet<Guid> UnloadedPages(RecordingEngine binding) =>
        [.. binding.Commands.OfType<ClosePage>().Where(closing => closing.KeepsState).Select(closing => closing.PageId)];

    [Fact]
    public void OrdinaryTabStaysResidentAfterHidingUntilItsLastConsumerLeaves() {
        var (app, engine, binding, clock, workspace, window, space, _) = ResidentHost();
        using var disposal = app;
        var (_, page) = ShowNewTab(app, engine, clock, workspace, window, space, "https://shared.example/");
        var (share, agent) = (Guid.NewGuid(), Guid.NewGuid());
        app.Send(new AcquirePageResidency(page, share));
        app.Send(new AcquirePageResidency(page, share));
        ShowNewTab(app, engine, clock, workspace, window, space, "https://shown.example/");
        app.Send(new AcquirePageResidency(page, agent));
        clock.Now += TimeSpan.FromMinutes(10);
        Assert.Empty(Unloaded(app.Drain()));
        app.Send(new ReleasePageResidency(page, share));
        app.Send(new ReleasePageResidency(page, share));
        app.Send(new ReportMemoryPressure(MemoryPressureLevel.Critical));
        Assert.Empty(UnloadedPages(binding));
        Assert.Equal([page], Unloaded(app.Send(new ReleasePageResidency(page, agent))));
        Assert.Equal(new ClosePage(page, KeepsState: true), binding.Commands[^1]);
    }

    [Fact]
    public void LastReleasePaysBackBudgetOverflowBeforeTheIdleDeadline() {
        var (app, engine, binding, clock, workspace, window, space, _) = ResidentHost();
        using var disposal = app;
        var (_, first) = ShowNewTab(app, engine, clock, workspace, window, space, "https://first.example/");
        var token = Guid.NewGuid();
        app.Send(new AcquirePageResidency(first, token));
        int budget = DevicePlatform.Desktop.Tabs.LivePageBudget!.Value;
        for (int index = 0; index < budget; index++) {
            var (_, page) = LiveTab(app, engine, workspace, window, space, $"https://page{index}.example/");
            app.Send(new AcquirePageResidency(page, Guid.NewGuid()));
        }
        Assert.Empty(UnloadedPages(binding));
        Assert.Equal([first], Unloaded(app.Send(new ReleasePageResidency(first, token))));
    }

    [Fact]
    public void ClosingAHeldTabDiscardsItsHoldsAndRejectsLateConsumers() {
        var (app, engine, binding, clock, workspace, window, space, _) = ResidentHost();
        using var disposal = app;
        var (tab, page) = ShowNewTab(app, engine, clock, workspace, window, space, "https://shared.example/");
        var token = Guid.NewGuid();
        app.Send(new AcquirePageResidency(page, token));
        app.Send(new CloseTab(workspace, window, space, tab));
        Assert.DoesNotContain(app.Workspace(workspace).Current.KnownSpace(space).Tabs, item => item.Id == tab);
        // On the Mac the page pool releases the archived tab's page.
        app.Send(new ReleasePage(page, KeepsState: true));
        Assert.Equal(new ClosePage(page, KeepsState: true), binding.Commands[^1]);
        Assert.Equal(new UnknownPage(page), Refusal(app, new ReleasePageResidency(page, token)));
        Assert.Equal(new UnknownPage(page), Refusal(app, new AcquirePageResidency(page, token)));
    }

    [Fact]
    public void PressureKeepsAnAgentsPagesUntilItsLastConnectionEndsOrThePersonTakesTheTab() {
        var (app, engine, binding, clock, workspace, window, space, _) = ResidentHost();
        using var disposal = app;
        var (owner, first, second) = (Guid.NewGuid(), Guid.NewGuid(), Guid.NewGuid());
        app.Send(new SetAgentPageResidency(owner, first, Held: true));
        app.Send(new SetAgentPageResidency(owner, second, Held: true));
        (Guid Tab, Guid Page) Open() {
            var (tab, page) = (Guid.NewGuid(), Guid.NewGuid());
            app.Send(new OpenAgentTab(workspace, space, tab, owner, "https://agent.example/"));
            app.Send(new OpenPage(page, workspace, space, tab, window));
            app.Report(engine, new PageCreated(page));
            app.Report(engine, new PageStateChanged(page, Showing("https://agent.example/")));
            return (tab, page);
        }
        var (taken, takenPage) = Open();
        var (left, leftPage) = Open();
        ShowNewTab(app, engine, clock, workspace, window, space, "https://shown.example/");
        app.Send(new SetAgentPageResidency(owner, first, Held: false));
        app.Send(new MoveTab(workspace, space, taken, TabPlacement.Current, null, null, LeavesSplit: false));
        Assert.Equal([takenPage], Unloaded(app.Send(new ReportMemoryPressure(MemoryPressureLevel.Critical))));
        Assert.DoesNotContain(leftPage, UnloadedPages(binding));

        app.Send(new SetAgentPageResidency(owner, second, Held: false));
        Assert.Equal([leftPage], Unloaded(app.Send(new ReportMemoryPressure(MemoryPressureLevel.Critical))));
        Assert.Equal(owner, app.Workspace(workspace).Current.KnownSpace(space).Tabs.Single(tab => tab.Id == left).AgentId);
    }

    [Fact]
    public void PressureUnloadsThePagesOffScreenLongestAndNeverOneShownPlayingOrKeptLoaded() {
        var (app, engine, binding, clock, workspace, window, space, keptTab) = ResidentHost();
        using var disposal = app;
        var kept = Guid.NewGuid();
        app.Send(new OpenPage(kept, workspace, space, keptTab, window));
        app.Report(engine, new PageCreated(kept));
        var (_, blank) = ShowNewTab(app, engine, clock, workspace, window, space, "https://blank.example/", blank: true);
        var (_, playing) = ShowNewTab(app, engine, clock, workspace, window, space, "https://playing.example/");
        app.Report(engine, new PageStateChanged(playing, Showing("https://playing.example/") with { Media = PageMediaActivity.Playing }));
        // A video paused in its Picture in Picture window, and a screen being
        // shared, run media as much as a video playing does.
        var (_, floating) = ShowNewTab(app, engine, clock, workspace, window, space, "https://floating.example/");
        app.Report(engine, new PageStateChanged(floating,
            Showing("https://floating.example/") with { Media = PageMediaActivity.PictureInPicture }));
        var (_, sharing) = ShowNewTab(app, engine, clock, workspace, window, space, "https://sharing.example/");
        app.Report(engine, new PageStateChanged(sharing, Showing("https://sharing.example/") with { Media = PageMediaActivity.Capturing }));
        var (_, second) = ShowNewTab(app, engine, clock, workspace, window, space, "https://second.example/");
        var (left, leftPage) = ShowNewTab(app, engine, clock, workspace, window, space, "https://left.example/");
        var (right, rightPage) = ShowNewTab(app, engine, clock, workspace, window, space, "https://right.example/");
        app.Send(new JoinSplit(workspace, window, space, right, left, null));
        app.Drain();

        // Eight pages fit every computer's budget.
        Assert.Empty(UnloadedPages(binding));

        // A warning takes at least one page when only one qualifies.
        Assert.Equal([second], Unloaded(app.Send(new ReportMemoryPressure(MemoryPressureLevel.Warning))));
        Assert.Equal(new ClosePage(second, KeepsState: true), binding.Commands[^1]);

        // The pages running media, the page showing nothing yet and both cards
        // of the split on screen stay whatever the level.
        Assert.Empty(Unloaded(app.Send(new ReportMemoryPressure(MemoryPressureLevel.Critical))));
        Assert.DoesNotContain(binding.Commands, command => command is ClosePage closing
            && (closing.PageId == kept || closing.PageId == blank || closing.PageId == playing || closing.PageId == floating
                || closing.PageId == sharing || closing.PageId == leftPage || closing.PageId == rightPage));
    }

    private static Engine RegisterResidentWebKit(OhmApp app, Guid space) {
        var engine = app.RegisterEngine(new EngineRegistration(EngineKind.WebKit,
            [.. EngineCapability.Required, EngineCapability.PageResidency], IsDefault: false), _ => { });
        app.Send(new ChooseSiteEngine(space, new WebAddress("https://webkit.example/").Origin!, EngineKind.WebKit));
        return engine;
    }

    [Fact]
    public void MacWarningUnloadsHalfTheEligiblePagesChromiumFirstThenOldestWithinTheEngine() {
        var (app, chromium, _, clock, workspace, window, space, _) = ResidentHost();
        using var disposal = app;
        var webKit = RegisterResidentWebKit(app, space);
        var (_, oldest) = ShowNewTab(app, webKit, clock, workspace, window, space, "https://webkit.example/");
        var (_, first) = ShowNewTab(app, chromium, clock, workspace, window, space, "https://first.example/");
        var (_, second) = ShowNewTab(app, chromium, clock, workspace, window, space, "https://second.example/");
        var (_, third) = ShowNewTab(app, chromium, clock, workspace, window, space, "https://third.example/");
        ShowNewTab(app, chromium, clock, workspace, window, space, "https://shown.example/");

        Assert.Equal([first, second], Unloaded(app.Send(new ReportMemoryPressure(MemoryPressureLevel.Warning))));
        Assert.Equal([third, oldest], Unloaded(app.Send(new ReportMemoryPressure(MemoryPressureLevel.Critical))));
    }

    [Fact]
    public void MacBudgetPrefersChromiumWhenPagesHaveBeenHiddenEquallyLong() {
        var (app, chromium, binding, clock, workspace, window, space, _) = ResidentHost();
        using var disposal = app;
        var webKit = RegisterResidentWebKit(app, space);
        var (_, light) = ShowNewTab(app, webKit, clock, workspace, window, space, "https://webkit.example/");
        var (_, heavy) = ShowNewTab(app, chromium, clock, workspace, window, space, "https://heavy.example/");
        int budget = DevicePlatform.Desktop.Tabs.LivePageBudget!.Value;
        for (int index = 2; index <= budget; index++)
            LiveTab(app, chromium, workspace, window, space, $"https://page{index}.example/");

        Assert.Equal([heavy], UnloadedPages(binding));
        Assert.NotNull(app.Pages.Hosted(light));
    }

    [Fact]
    public void AnUnloadedTabRestoresItsPageOnceAtTheSameAddressAndAClosedTabFreesWhatItKept() {
        var (app, engine, binding, clock, workspace, window, space, _) = ResidentHost();
        using var disposal = app;
        var (tab, page) = ShowNewTab(app, engine, clock, workspace, window, space, "https://kept.example/");
        var (other, otherPage) = ShowNewTab(app, engine, clock, workspace, window, space, "https://other.example/");
        ShowNewTab(app, engine, clock, workspace, window, space, "https://shown.example/");
        var kept = new PageRestoreState("https://kept.example/", [1, 2, 3]);

        // Critical pressure takes every page it may.
        Assert.Equal([page, otherPage], Unloaded(app.Send(new ReportMemoryPressure(MemoryPressureLevel.Critical))));
        app.Report(engine, new PageClosed(page, kept));
        app.Report(engine, new PageClosed(otherPage, kept with { Url = "https://other.example/" }));

        // The tab's next page restores what it kept, heading there at once; the one after loads anew.
        var restored = Guid.NewGuid();
        var opened = Assert.Single(app.Send(new OpenPage(restored, workspace, space, tab, window)).OfType<PageOpened>());
        Assert.Equal("https://kept.example/", opened.Page.Live.PendingUrl);
        Assert.Equal(new CreatePage(restored, ProfileOf(app, workspace, space), IsPrivate: false, window, kept), binding.Commands[^1]);
        app.Send(new ReleasePage(restored, KeepsState: false));
        app.Send(new OpenPage(Guid.NewGuid(), workspace, space, tab, window));
        Assert.Null(Assert.IsType<CreatePage>(binding.Commands[^1]).RestoreState);

        // A tab that closes frees what it kept, even when it is reopened later.
        app.Send(new CloseTab(workspace, window, space, other));
        app.Send(new RestoreArchivedTab(workspace, window, space, other));
        app.Send(new OpenPage(Guid.NewGuid(), workspace, space, other, window));
        Assert.Null(Assert.IsType<CreatePage>(binding.Commands[^1]).RestoreState);
    }

    [Fact]
    public void ASharedPinLosesItsKeptPageWhenItsOwnerStopsSharingIt() {
        const string address = "https://shared.example/";
        var (owner, client, profile, pin) = (Guid.NewGuid(), Guid.NewGuid(), Guid.NewGuid(), Guid.NewGuid());
        var session = SessionOf(
            SpaceOf(owner, profile, "Work", tabs: [TabOf(pin, url: address, placement: "pinned")]),
            Joined(SpaceOf(client, Guid.NewGuid(), "Client"), owner, profile, at: 100));
        var (app, engine, binding, workspace, window) = PageHost(session);
        using var disposal = app;
        app.Send(new ShowSpace(window, client));
        var page = Guid.NewGuid();
        app.Send(new OpenPage(page, workspace, client, pin, window));
        app.Report(engine, new PageCreated(page));
        app.Report(engine, new PageHistoryReported(page, [new PageHistoryEntry(Guid.NewGuid(), address, "")], 0));
        app.Send(new ReleasePage(page, KeepsState: true));
        app.Report(engine, new PageClosed(page, new PageRestoreState(address, [1])));
        app.Send(new ShowSpace(window, owner));
        Assert.NotNull(app.Query(new ArchivedPageHistory(page)).Archive);

        app.Send(new TogglePin(workspace, owner, pin));
        Assert.Null(app.Query(new ArchivedPageHistory(page)).Archive);
        app.Send(new TogglePin(workspace, owner, pin));
        app.Send(new OpenPage(Guid.NewGuid(), workspace, client, pin, window));
        Assert.Null(Assert.IsType<CreatePage>(binding.Commands[^1]).RestoreState);
    }

    [Fact]
    public void TheLivePageBudgetUnloadsThePagesOffScreenLongestAndNeverOneItMayNotTake() {
        var (app, engine, binding, clock, workspace, window, space, keptTab) = ResidentHost();
        using var disposal = app;
        var kept = Guid.NewGuid();
        app.Send(new OpenPage(kept, workspace, space, keptTab, window));
        app.Report(engine, new PageCreated(kept));
        var (_, blank) = ShowNewTab(app, engine, clock, workspace, window, space, "https://blank.example/", blank: true);
        var (_, playing) = ShowNewTab(app, engine, clock, workspace, window, space, "https://playing.example/");
        app.Report(engine, new PageStateChanged(playing, Showing("https://playing.example/") with { Media = PageMediaActivity.Playing }));
        var (_, shared) = ShowNewTab(app, engine, clock, workspace, window, space, "https://shared.example/");
        app.Send(new AcquirePageResidency(shared, Guid.NewGuid()));
        var protectedPages = new[] { kept, blank, playing, shared };

        // However many tabs open, the desktop keeps to its budget: the four
        // pages it may not take, the one on screen, and those off screen the
        // shortest.
        int budget = DevicePlatform.Desktop.Tabs.LivePageBudget!.Value;
        var opened = new List<Guid>();
        for (int index = 0; index < budget + 4; index++) {
            opened.Add(ShowNewTab(app, engine, clock, workspace, window, space, $"https://page{index}.example/").Page);
            var unloaded = UnloadedPages(binding);
            Assert.InRange(protectedPages.Length + opened.Count(page => !unloaded.Contains(page)), 1, budget);
            Assert.Equal(opened.Take(Math.Max(0, opened.Count + protectedPages.Length - budget)), opened.Where(unloaded.Contains));
        }
        Assert.DoesNotContain(UnloadedPages(binding), protectedPages.Contains);
    }

    [Theory]
    [InlineData(4, 8)]
    [InlineData(16, 8)]
    [InlineData(24, 8)]
    [InlineData(32, 10)]
    [InlineData(36, 12)]
    [InlineData(64, 12)]
    public void TheMacPageBudgetScalesWithMemoryUpToTwelvePages(long gigabytes, int pages) =>
        Assert.Equal(pages, TabRules.LivePagesFor(gigabytes << 30));

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public void IdlePagesExpireInOrderWithoutOpeningAnotherPage(bool mobile) {
        var (app, engine, binding, clock, workspace, window, space, _) = ResidentHost(mobile ? DevicePlatform.Mobile : DevicePlatform.Desktop);
        using var disposal = app;
        var (_, first) = ShowNewTab(app, engine, clock, workspace, window, space, "https://first.example/");
        var (_, second) = ShowNewTab(app, engine, clock, workspace, window, space, "https://second.example/");
        ShowNewTab(app, engine, clock, workspace, window, space, "https://shown.example/");
        clock.Now += TimeSpan.FromMinutes(9) - TimeSpan.FromTicks(1);
        Assert.Empty(Unloaded(app.Drain()));
        clock.Now += TimeSpan.FromTicks(1);
        Assert.Equal([first], Unloaded(app.Drain()));
        Assert.Equal(new ClosePage(first, KeepsState: true), binding.Commands[^1]);
        clock.Now += TimeSpan.FromMinutes(1);
        Assert.Equal([second], Unloaded(app.Drain()));
        Assert.Empty(Unloaded(app.Drain()));
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public async Task EndingPlaybackOrTheLastHoldRearmsTheHostWakeForTheRemainingIdleTime(bool held) {
        var (app, engine, binding, clock, workspace, window, space, _) = ResidentHost();
        using var disposal = app;
        var snapshot = Showing("https://playing.example/");
        var (_, playing) = ShowNewTab(app, engine, clock, workspace, window, space, snapshot.Url!);
        var token = Guid.NewGuid();
        if (held) app.Send(new AcquirePageResidency(playing, token));
        else app.Report(engine, new PageStateChanged(playing, snapshot with { Media = PageMediaActivity.Playing }));
        ShowNewTab(app, engine, clock, workspace, window, space, "https://shown.example/");
        var remaining = TimeSpan.FromMilliseconds(50);
        clock.Now += TimeSpan.FromMinutes(10) - remaining;
        if (held) app.Send(new ReleasePageResidency(playing, token));
        else app.Report(engine, new PageStateChanged(playing, snapshot));
        app.Drain();
        var woke = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        app.SetWake(() => woke.TrySetResult());
        clock.Now += remaining;
        await woke.Task.WaitAsync(TimeSpan.FromSeconds(5));
        Assert.Empty(UnloadedPages(binding));
        Assert.Equal([playing], Unloaded(app.Drain()));
    }

    [Fact]
    public void IdleExpiryProtectsTheVisibleSplitKeptTabsAgentsAndMediaUntilPlaybackEnds() {
        var (app, engine, binding, clock, workspace, window, space, keptTab) = ResidentHost();
        using var disposal = app;
        app.Send(new TogglePin(workspace, space, keptTab));
        var kept = Guid.NewGuid();
        app.Send(new OpenPage(kept, workspace, space, keptTab, window));
        app.Report(engine, new PageCreated(kept));
        app.Report(engine, new PageStateChanged(kept, Showing("https://example.com/article#one")));
        var (tab, agent, owner, token) = (Guid.NewGuid(), Guid.NewGuid(), Guid.NewGuid(), Guid.NewGuid());
        app.Send(new SetAgentPageResidency(owner, token, Held: true));
        app.Send(new OpenAgentTab(workspace, space, tab, owner, "https://agent.example/"));
        app.Send(new OpenPage(agent, workspace, space, tab, window));
        app.Report(engine, new PageCreated(agent));
        app.Report(engine, new PageStateChanged(agent, Showing("https://agent.example/")));

        Guid Playing(string address, PageMediaActivity media) {
            var (_, page) = ShowNewTab(app, engine, clock, workspace, window, space, address);
            app.Report(engine, new PageStateChanged(page, Showing(address) with { Media = media }));
            return page;
        }

        var playing = Playing("https://playing.example/", PageMediaActivity.Playing);
        Playing("https://floating.example/", PageMediaActivity.PictureInPicture);
        Playing("https://sharing.example/", PageMediaActivity.Capturing);
        var (_, idle) = ShowNewTab(app, engine, clock, workspace, window, space, "https://idle.example/");
        var (left, _) = ShowNewTab(app, engine, clock, workspace, window, space, "https://left.example/");
        var (right, _) = ShowNewTab(app, engine, clock, workspace, window, space, "https://right.example/");
        app.Send(new JoinSplit(workspace, window, space, right, left, null));
        clock.Now += TimeSpan.FromMinutes(10);
        Assert.Equal([idle], Unloaded(app.Drain()));
        Assert.Equal([idle], UnloadedPages(binding));
        Assert.Equal([agent], Unloaded(app.Send(new SetAgentPageResidency(owner, token, Held: false))));

        app.Report(engine, new PageStateChanged(playing, Showing("https://playing.example/")));
        Assert.Equal([playing], Unloaded(app.Drain()));
        Assert.Equal(new ClosePage(playing, KeepsState: true), binding.Commands[^1]);
    }

    [Fact]
    public void APageOffScreenPastTheIdleLimitUnloadsWhenAnotherBecomesLive() {
        var (app, engine, binding, clock, workspace, window, space, _) = ResidentHost();
        using var disposal = app;
        var webKit = RegisterResidentWebKit(app, space);
        var (_, older) = ShowNewTab(app, webKit, clock, workspace, window, space, "https://webkit.example/");
        var (_, idle) = ShowNewTab(app, engine, clock, workspace, window, space, "https://idle.example/");
        var (_, recent) = ShowNewTab(app, engine, clock, workspace, window, space, "https://recent.example/");
        // The next two tabs open nine and ten minutes after Chromium hid.
        clock.Now += TimeSpan.FromMinutes(8);
        ShowNewTab(app, engine, clock, workspace, window, space, "https://next.example/");
        Assert.Empty(UnloadedPages(binding));

        ShowNewTab(app, engine, clock, workspace, window, space, "https://after.example/");
        Assert.Equal([idle], UnloadedPages(binding));
        Assert.DoesNotContain(recent, UnloadedPages(binding));
        Assert.NotNull(app.Pages.Hosted(older));

        // Nine minutes later the WebKit page reaches twenty minutes just
        // as the more recent Chromium page reaches ten.
        clock.Now += TimeSpan.FromMinutes(9) - TimeSpan.FromTicks(1);
        Assert.Empty(Unloaded(app.Drain()));
        clock.Now += TimeSpan.FromTicks(1);
        Assert.Equivalent(new[] { older, recent }, Unloaded(app.Drain()), strict: true);
    }

    [Fact]
    public void OnMobileAWarningTakesOnePageAndCriticalPressureEveryOneItMay() {
        var (app, engine, _, clock, workspace, window, space, _) = ResidentHost(DevicePlatform.Mobile);
        using var disposal = app;
        var (_, first) = ShowNewTab(app, engine, clock, workspace, window, space, "https://first.example/");
        var (_, second) = ShowNewTab(app, engine, clock, workspace, window, space, "https://second.example/");
        var (_, third) = ShowNewTab(app, engine, clock, workspace, window, space, "https://third.example/");
        var (_, shown) = ShowNewTab(app, engine, clock, workspace, window, space, "https://shown.example/");

        Assert.Equal([first], Unloaded(app.Send(new ReportMemoryPressure(MemoryPressureLevel.Warning))));
        var critical = Unloaded(app.Send(new ReportMemoryPressure(MemoryPressureLevel.Critical))).ToList();
        Assert.Equal([second, third], critical);
        Assert.DoesNotContain(shown, critical);
    }

    #endregion
}

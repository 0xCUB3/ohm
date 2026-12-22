using OhmKernel.Application;
using OhmKernel.Contracts;

using Xunit;

namespace OhmKernel.Tests;

/// What Ohm blocked names the websites a person visited, so it is counted by
/// domain alone, never for a private window, and goes with their history.
public sealed partial class BrowserContractsTests {
    [Fact]
    public void ThePrivacyReportSurvivesARelaunchAndGoesWithTheHistory() {
        using var directory = new StorageDirectory();
        Guid spaceId;
        {
            var (app, workspace, _) = DeviceApp(directory);
            using var disposal = app;
            var engine = app.RegisterEngine(new EngineRegistration(EngineKind.WebKit, EngineCapability.Required, true), _ => { });
            spaceId = app.Workspace(workspace).Current.Spaces.First().Id;
            var window = Guid.NewGuid();
            app.Send(new OpenWindow(window, workspace, false, null, spaceId, [], true));
            var (_, page) = LiveTab(app, engine, workspace, window, spaceId);
            app.Report(engine, new NavigationCommitted(page, "https://www.news.example/story?id=1", false));
            var first = Assert.Single(app.Send(new RecordBlockedRequests(page, StartsDocument: true,
                [new("a.ads.example", 2), new("b.ads.example", 1), new("stats.example", 1), new("", 4), new("bad.example", 0)]))
                .OfType<PageBlockingChanged>());
            Assert.Equal(4, first.Blocking.Requests);
            Assert.Equal([new("ads.example", 3), new("stats.example", 1)], first.Blocking.Trackers);
            app.Report(engine, new NavigationCommitted(page, "https://shop.example/", false));
            var second = Assert.Single(app.Send(new RecordBlockedRequests(page, StartsDocument: true, [new("ads.example", 1)]))
                .OfType<PageBlockingChanged>());
            Assert.Equal([new("ads.example", 1)], second.Blocking.Trackers);
            // Counts that wait to be saved are written before the app may end.
            app.Device.AcceptQuit();
        }
        {
            var (app, workspace, _) = DeviceApp(directory);
            using var disposal = app;
            var report = app.Query(new GetPrivacyReport(workspace, spaceId));
            Assert.Equal(5, report.Requests);
            Assert.Equal([("news.example", "ads.example, stats.example", 4), ("shop.example", "ads.example", 1)], report.Websites.Select(Row));
            Assert.Equal([("ads.example", "news.example, shop.example", 4), ("stats.example", "news.example", 1)], report.Trackers.Select(Row));
            static (string, string, int) Row(PrivacyReportEntry entry) => (entry.Domain, string.Join(", ", entry.Related), entry.Requests);
            app.Send(new RemoveHistoryAddress(workspace, spaceId, "https://shop.example/"));
            Assert.Equal("news.example", Assert.Single(app.Query(new GetPrivacyReport(workspace, spaceId)).Websites).Domain);
            app.Send(new ClearHistory(workspace, spaceId, BrowsingDataRange.LastHour));
            Assert.Equal(0, app.Query(new GetPrivacyReport(workspace, spaceId)).Requests);
        }
        var (again, kept, _) = DeviceApp(directory);
        using var finalDisposal = again;
        Assert.Empty(again.Query(new GetPrivacyReport(kept, spaceId)).Websites);
    }

    [Fact]
    public void APrivateWindowCountsItsPageAndRecordsNothing() {
        using var directory = new StorageDirectory();
        var (app, workspace, _) = DeviceApp(directory);
        using var disposal = app;
        var engine = app.RegisterEngine(new EngineRegistration(EngineKind.WebKit, EngineCapability.Required, true), _ => { });
        var privateWorkspace = TestWorkspaces.Opened(app.Send(new OpenWorkspace(WorkspaceKind.Private, null)));
        var space = app.Workspace(privateWorkspace).Current.Spaces.First().Id;
        var window = Guid.NewGuid();
        app.Send(new OpenWindow(window, privateWorkspace, false, null, space, [], false));
        var (_, page) = LiveTab(app, engine, privateWorkspace, window, space);
        app.Report(engine, new NavigationCommitted(page, "https://news.example/", false));
        var counted = Assert.Single(app.Send(new RecordBlockedRequests(page, true, [new("ads.example", 1)])).OfType<PageBlockingChanged>());
        Assert.Equal(1, counted.Blocking.Requests);
        Assert.Equal(0, app.Query(new GetPrivacyReport(privateWorkspace, space)).Requests);
        Assert.All(app.Workspace(workspace).Current.Spaces, kept => Assert.Equal(0, app.Query(new GetPrivacyReport(workspace, kept.Id)).Requests));
    }
}

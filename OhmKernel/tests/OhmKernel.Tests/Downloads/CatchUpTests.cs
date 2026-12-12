using OhmKernel.Application;
using OhmKernel.Contracts;
using OhmKernel.Domain;

using Xunit;

namespace OhmKernel.Tests;

/// A read model that starts after the app hears what it missed: the engines
/// and the shortcuts they offer, the search catalog, where each Space's
/// downloads go (which a desktop window reads for its Settings and for each
/// download, and which the core publishes only as they change), every page
/// open now (so a
/// window whose interface loads again shows the pages its engine still holds),
/// every download the core keeps, in its order, then the questions still
/// waiting on the person, each until it settles.
public sealed partial class BrowserContractsTests {
    [Fact]
    public void ALateReadModelCatchesUpOnWhatTheDeviceHoldsAndTheQuestionsStillWaiting() {
        var (app, engine, _, page, workspace, _, space, _) = LivePage();
        using var disposal = app;
        var profile = ProfileOf(app, workspace, space);
        var folder = new SpaceDownloadPreferences(space, AsksWhereToSave: true, new DownloadFolder("Reports", [1, 2, 3]));
        app.Send(new SetSpaceDownloads(folder));
        app.Send(new SetDefaultPageZoom(1.25));

        // An engine report asks whether to keep a download it warned about.
        app.Report(engine, new EngineDownloadChanged(Transfer(profile, page, EngineDownloadState.AwaitingApproval,
            warning: EngineDownloadWarning.DangerousFile, token: "danger:file")));
        var asked = app.Drain();
        var record = asked.OfType<DownloadUpdated>().Last().Download;
        var approval = asked.OfType<DownloadApprovalAsked>().Single();

        var caught = app.Query(new CatchUp()).Changes;
        Assert.Equal(engine.Kind, Assert.Single(Assert.IsType<EnginesChanged>(caught[0]).Roster.Engines).Kind);
        Assert.Contains(Assert.IsType<ShortcutsChanged>(caught[1]).Bindings,
            binding => binding.Command == ShortcutCommand.NewTab && binding.Keys is not null);
        Assert.NotEmpty(Assert.IsType<SearchCatalogChanged>(caught[2]).Providers);
        Assert.Equal(1.25, Assert.IsType<PagePreferencesChanged>(caught[3]).Preferences.DefaultZoom);
        Assert.Equal(folder, Assert.Single(Assert.IsType<DownloadPreferencesChanged>(caught[4]).Spaces));
        Assert.Equal(page, Assert.IsType<PageOpened>(caught[5]).Page.Id);
        Assert.Equal(new Change[] { new DownloadUpdated(record, 0), approval }, caught.Skip(6));

        // Once the person answers, the question no longer waits; the download stays.
        app.Send(new AnswerDownloadApproval(approval.PromptId, Approved: false));
        caught = app.Query(new CatchUp()).Changes;
        Assert.DoesNotContain(caught, change => change is DownloadApprovalAsked);
        Assert.Equal(record.Id, Assert.IsType<DownloadUpdated>(Assert.Single(caught.Skip(6))).Download.Id);
    }

    [Fact]
    public void ALateReadModelCatchesUpOnWindowsShowingTheSameTab() {
        using var app = new OhmApp(new AppConfiguration(null, DevicePlatform.Windows));
        var fixture = SavedSession();
        var workspace = Guid.NewGuid();
        app.Device.AttachPersistent(TestWorkspaces.Session(fixture.Document["session"]!), legacySelection: null, workspace);
        var first = Guid.NewGuid();
        var second = Guid.NewGuid();
        var shown = new ShownTab(fixture.Space, fixture.Tab);
        app.Send(new OpenWindow(first, workspace, Saved: true, null, fixture.Space, [shown], RestoresTabs: true));
        app.Send(new OpenWindow(second, workspace, Saved: true, null, fixture.Space, [shown], RestoresTabs: true));

        var windows = app.Query(new CatchUp()).Changes.OfType<WindowChanged>().Select(change => change.Window).ToArray();
        Assert.Equal(new[] { first, second }.Order(), windows.Select(window => window.Id).Order());
        Assert.All(windows, window => Assert.Contains(shown, window.ShownTabs));
    }
}

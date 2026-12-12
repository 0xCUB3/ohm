using OhmKernel.Application;
using OhmKernel.Contracts;
using OhmKernel.Domain;

using Xunit;

namespace OhmKernel.Tests;

/// A page whose renderer stopped comes back by the core's budget: a page on
/// screen reloads at once, one nobody sees spends nothing and reloads once it
/// is shown, and past the budget the failure stays until the person asks for
/// the page again.
public sealed partial class BrowserContractsTests {
    private static PageCrashed Crashed(Guid page) => new(page, "ChromiumTerminationStatus", 3);

    private static int Recoveries(RecordingEngine binding, Guid page) =>
        binding.Commands.Count(command => command == new RecoverPage(page));

    [Fact]
    public void APageNobodySeesSpendsNothingAndItsRecoveryOnceShownCountsAgainstTheBudget() {
        var (app, engine, binding, page, _, window, space, tab) = LivePage();
        using var disposal = app;
        app.Send(new ShowTab(window, space, null));
        app.Report(engine, new PageStateChanged(page, Showing("https://example.com/", "Example")));
        app.Drain();

        // However often the system ends it out of sight, the page shows no
        // failure and nothing reloads it.
        for (var crash = 0; crash <= ProcessRecoveryAction.MaximumAutomaticReloads; crash++) app.Report(engine, Crashed(page));
        Assert.DoesNotContain(app.Drain(), change => change is PageChanged { Page.Live.Failure: not null });
        Assert.Equal(0, Recoveries(binding, page));

        // Showing nothing brings nothing back; showing the page's tab does, once.
        app.Send(new ShowTab(window, space, null));
        Assert.Equal(0, Recoveries(binding, page));
        app.Send(new ShowTab(window, space, tab));
        app.Send(new ShowTab(window, space, tab));
        Assert.Equal(1, Recoveries(binding, page));

        // That recovery spent the budget as a crash in view does: a page that
        // keeps stopping once shown ends at the failure, not in a reload loop.
        for (var crash = 2; crash <= ProcessRecoveryAction.MaximumAutomaticReloads; crash++) app.Report(engine, Crashed(page));
        app.Report(engine, Crashed(page));
        Assert.Equal(ProcessRecoveryAction.MaximumAutomaticReloads, Recoveries(binding, page));
        Assert.Equal(NavigationError.WebContentProcessStopped, Live(app.Drain()).Failure?.Error);
    }

    public static TheoryData<string> Platforms => new(DevicePlatform.All.Select(platform => platform.Name));

    [Theory]
    [MemberData(nameof(Platforms))]
    public void AFinishedAutomaticReloadDoesNotRenewTheCrashBudget(string platformName) {
        var fixture = SavedSession();
        var platform = DevicePlatform.All.Single(candidate => candidate.Name == platformName);
        var (app, engine, binding, workspace, window) = PageHost(fixture.Document["session"]!, platform: platform);
        using var disposal = app;
        var page = Guid.NewGuid();
        const string address = "https://example.com/";
        app.Send(new ShowTab(window, fixture.Space, fixture.Tab));
        app.Send(new OpenPage(page, workspace, fixture.Space, fixture.Tab, window));
        app.Report(engine, new PageCreated(page));
        for (var crash = 0; crash <= ProcessRecoveryAction.MaximumAutomaticReloads; crash++) {
            app.Report(engine, new NavigationCommitted(page, address, SameDocument: false));
            app.Report(engine, new PageStateChanged(page, Showing(address, "Example")));
            app.Report(engine, new NavigationFinished(page, address, "Example"));
            app.Report(engine, Crashed(page));
        }

        Assert.Equal(ProcessRecoveryAction.MaximumAutomaticReloads, Recoveries(binding, page));
        Assert.Equal(NavigationError.WebContentProcessStopped, app.Pages.Hosted(page)?.Live.Failure?.Error);
        app.Send(new LoadAddress(page, address));
        app.Report(engine, Crashed(page));
        Assert.Equal(ProcessRecoveryAction.MaximumAutomaticReloads + 1, Recoveries(binding, page));
    }
}

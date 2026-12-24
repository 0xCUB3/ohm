using OhmKernel.Application;
using OhmKernel.Contracts;

using Xunit;

namespace OhmKernel.Tests;

/// A page moving to another engine: the old engine closes it and nothing it
/// asked or reports afterwards counts, the new engine creates it and then
/// loads the address it showed, and a navigation to a site chosen for another
/// engine moves the page there.
public sealed partial class BrowserContractsTests {
    [Fact]
    public void APageMovesToAnotherEngineThatLoadsWhatItShowedAndTheOldEnginesQuestionsEnd() {
        var (app, webKit, webKitBinding, page, workspace, window, space, _) = LivePage();
        using var disposal = app;
        var chromiumBinding = new RecordingEngine();
        var chromium = app.RegisterEngine(new EngineRegistration(EngineKind.Chromium, [.. EngineCapability.Required, EngineCapability.Reader],
            IsDefault: false), chromiumBinding.Run);
        const string article = "https://example.com/article";
        app.Send(new Navigate(page, article));
        var prompt = Guid.NewGuid();
        app.Report(webKit, new ScriptDialogOpened(prompt, page, Confirmation));
        app.Drain();

        // The old engine closes the page keeping its history, its question ends, and the new engine creates the page heading to what it showed.
        app.Send(new RehostPage(page, EngineKind.Chromium));
        Assert.Equal(new CheckBeforeUnload(page), webKitBinding.Commands[^1]);
        Assert.Empty(chromiumBinding.Commands);
        app.Report(webKit, new BeforeUnloadAnswered(page, Proceeds: true));
        var moved = app.Drain();
        var state = Assert.Single(moved.OfType<PageChanged>()).Page;
        Assert.Equal((EngineKind.Chromium, PagePhase.Opening, article), (state.Engine, state.Phase, state.Live.Address));
        Assert.Contains(new PromptSettled(prompt), moved);
        Assert.Equal(new ClosePage(page, KeepsState: true), webKitBinding.Commands[^1]);
        var profile = Assert.IsType<ReadSiteCookies>(Assert.Single(chromiumBinding.Commands)).ProfileId;
        CarryNothing(app, (webKit, webKitBinding), (chromium, chromiumBinding));
        Assert.Equal(new CreatePage(page, profile, IsPrivate: false, window, RestoreState: null), chromiumBinding.Commands[^1]);

        // What the old engine reports about the page changes nothing, and the new one loads once it has created it.
        app.Report(webKit, new PageClosed(page, RestoreState: null));
        app.Report(webKit, new NavigationCommitted(page, "https://example.com/elsewhere", SameDocument: false));
        Assert.Empty(app.Drain());
        app.Report(chromium, new PageCreated(page));
        Assert.Equal(PagePhase.Live, Assert.IsType<PageChanged>(Assert.Single(app.Drain())).Page.Phase);
        Assert.Equal(new LoadPage(page, article), chromiumBinding.Commands[^1]);

        // A page already on the engine stays, and one that is not open cannot move.
        int commands = chromiumBinding.Commands.Count;
        Assert.Empty(app.Send(new RehostPage(page, EngineKind.Chromium)));
        Assert.Equal(commands, chromiumBinding.Commands.Count);
        Assert.Equal(new UnknownPage(workspace), Refusal(app, new RehostPage(workspace, EngineKind.WebKit)));

        // A navigation the document starts toward a site chosen for another engine moves the page there, which loads it.
        const string video = "https://video.example/watch";
        app.Send(new ChooseSiteEngine(space, new WebAddress(video).Origin!, EngineKind.WebKit));
        app.Report(chromium, new NavigationStarted(page, "https://example.com/next#part", SameDocument: false));
        Assert.Equal(new LoadPage(page, article), chromiumBinding.Commands[^1]);
        app.Report(chromium, new NavigationStarted(page, video, SameDocument: false));
        // The engine it left hosts no page now, so what only that engine supports is no longer offered.
        Assert.DoesNotContain(EngineCapability.Reader, Assert.Single(app.Drain().OfType<EnginesChanged>()).Roster.Offered);
        Assert.Equal(new ClosePage(page, KeepsState: true), chromiumBinding.Commands[^1]);
        CarryNothing(app, (webKit, webKitBinding), (chromium, chromiumBinding));
        Assert.IsType<CreatePage>(webKitBinding.Commands[^1]);
        app.Report(webKit, new PageCreated(page));
        Assert.Equal(new LoadPage(page, video), webKitBinding.Commands[^1]);

        // So does a load the person asks for.
        app.Send(new ChooseSiteEngine(space, new WebAddress(article).Origin!, EngineKind.Chromium));
        app.Send(new Navigate(page, article));
        Assert.Equal(new CheckBeforeUnload(page), webKitBinding.Commands[^1]);
        app.Report(webKit, new BeforeUnloadAnswered(page, Proceeds: true));
        Assert.Equal(new ClosePage(page, KeepsState: true), webKitBinding.Commands[^1]);
        CarryNothing(app, (webKit, webKitBinding), (chromium, chromiumBinding));
        Assert.IsType<CreatePage>(chromiumBinding.Commands[^1]);
    }

    /// The page's engine rows, by title, with whether each is checked.
    private static (string Title, bool? Checked, MenuChoice Choice)[] EngineRows(OhmApp app, Guid page) =>
        [.. app.Query(new PageEngineMenu(page)).Rows.Select(row => row switch {
            MenuActionRow { Title: MenuComposedTitle { Argument: MenuEngineTitle engine } title } action =>
                (title.Label.Text.Replace("%@", engine.Engine.Title, StringComparison.Ordinal), (bool?)null, action.Choice),
            MenuToggleRow { Title: MenuPairTitle { First: MenuEngineTitle engine } title } toggle =>
                ($"{title.Label.Name} {engine.Engine.Title} {title.Second}", toggle.IsChecked, toggle.Choice),
            _ => throw new InvalidOperationException($"{row} is no engine row."),
        })];

    [Fact]
    public void APageReloadedInAnotherEngineStaysThereOnItsSiteAndItsSiteReturnsToTheUsualEngine() {
        var (app, chromium, chromiumBinding, webKit, webKitBinding, page, workspace, _, space, tab) = ChromiumPage();
        using var disposal = app;
        var url = TabUrl(app, workspace, space, tab);
        var site = new WebAddress(url).Origin!;
        void Choose(int row) {
            app.Send(new ChooseMenuEntry(EngineRows(app, page)[row].Choice, new CommandContext(null, page, InterfaceLayoutDirection.LeftToRight)));
            var (engine, binding) = Hosting();
            if (binding.Commands[^1] is CheckBeforeUnload) app.Report(engine, new BeforeUnloadAnswered(page, Proceeds: true));
        }
        (Engine, RecordingEngine) Hosting() =>
            app.Pages.Hosted(page)!.Engine.Kind == EngineKind.Chromium ? (chromium, chromiumBinding) : (webKit, webKitBinding);
        EngineKind Engine() => app.Pages.Hosted(page)!.Engine.Kind;
        void Arrive(Engine engine, string address) {
            app.Report(engine, new PageCreated(page));
            app.Report(engine, new NavigationStarted(page, address, SameDocument: false));
            app.Report(engine, new NavigationCommitted(page, address, SameDocument: false));
            app.Report(engine, new PageStateChanged(page, PageSnapshot.Blank with { Url = address }));
        }

        app.Report(chromium, new PageStateChanged(page, PageSnapshot.Blank with { Url = url }));
        Assert.Equal([("Reload in WebKit", null), ($"useEngineThisSession WebKit {site.Host}", (bool?)false)],
            EngineRows(app, page).Select(row => (row.Title, row.Checked)));

        // Always using WebKit moves the page and checks the row.
        Choose(1);
        Arrive(webKit, url);
        Assert.Equal(EngineKind.WebKit, Engine());
        Assert.Equal([("Reload in Chromium", null), ($"useEngineThisSession WebKit {site.Host}", (bool?)true)],
            EngineRows(app, page).Select(row => (row.Title, row.Checked)));

        // Reloading once in Chromium stays there while the page is on the site, though the site is chosen for WebKit
        // and Chromium cannot play what it asks for. The person's next site follows its own choice.
        Choose(0);
        Arrive(chromium, url);
        app.Report(chromium, new NavigationStarted(page, url + "#again", SameDocument: false));
        app.Report(chromium, new ProtectedMediaUnavailable(page, KeySystem.Widevine));
        app.Send(new Navigate(page, url));
        Assert.Equal(EngineKind.Chromium, Engine());
        Assert.IsType<LoadPage>(chromiumBinding.Commands[^1]);
        const string elsewhere = "https://elsewhere.example/";
        app.Send(new ChooseSiteEngine(space, new WebAddress(elsewhere).Origin!, EngineKind.WebKit));
        app.Report(chromium, new NavigationStarted(page, elsewhere, SameDocument: false));
        Assert.Equal(EngineKind.WebKit, Engine());

        // Unchecking the row forgets the choice and takes the page back, unless the page asks to stay.
        Arrive(webKit, elsewhere);
        app.Send(new ForgetPageEngine(page));
        app.Report(webKit, new BeforeUnloadAnswered(page, Proceeds: false));
        Assert.Equal(EngineKind.WebKit, app.Device.ChosenEngine(space, new WebAddress(elsewhere).Origin!));
        Choose(1);
        Assert.Equal(EngineKind.Chromium, Engine());
        Assert.Null(app.Device.ChosenEngine(space, new WebAddress(elsewhere).Origin!));

        // A device with one engine offers nothing.
        app.UnregisterEngine(webKit);
        Assert.Empty(EngineRows(app, page));
    }
}

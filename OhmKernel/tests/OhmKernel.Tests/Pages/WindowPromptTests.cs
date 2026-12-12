using System.Collections;
using System.Reflection;

using OhmKernel.Application;
using OhmKernel.Contracts;

using Xunit;

namespace OhmKernel.Tests;

/// The questions waiting on the person, as each window reads them: a question
/// belongs to the window and Space its page, download or review began in,
/// only that window lists and answers it, one whose page goes or moves is
/// refused once, each kind offers the Mac's buttons and what each commits,
/// and nothing the person types reaches a change, an answer or a refusal.
public sealed partial class BrowserContractsTests {
    #region Types

    /// Two Spaces of one workspace on a WebKit binding, with a window showing
    /// the first Space's tab and holding the second's page out of sight, and
    /// another window holding a Quick Window's page of the first Space.
    private sealed record PromptDesk(OhmApp App, Engine Engine, RecordingEngine Binding, Guid Workspace, Guid Window, Guid Other,
        Guid First, Guid Second, Guid Shown, Guid Hidden, Guid Quick) : IDisposable {
        public void Dispose() => App.Dispose();

        public WindowPromptAnswer Queue(Guid window) => App.Query(new WindowPromptQueue(window));

        public IReadOnlyList<Guid> Waiting(Guid window) => [.. Queue(window).Waiting.Select(prompt => prompt.PromptId)];
    }

    #endregion

    #region Fixtures

    private static PromptDesk Desk(DevicePlatform? platform = null, EngineKind? kind = null) {
        var session = TwoSpaceSession();
        var (first, second) = (SpaceId(session["spaces"]![0]!), SpaceId(session["spaces"]![1]!));
        var app = new OhmApp(new AppConfiguration(null, platform ?? DevicePlatform.Desktop));
        var binding = new RecordingEngine();
        var engine = app.RegisterEngine(
            new EngineRegistration(Kind: kind ?? EngineKind.WebKit, Capabilities: EngineCapability.Required, IsDefault: true), binding.Run);
        var workspace = TestWorkspaces.Open(app, session);
        var window = Guid.NewGuid();
        app.Send(new OpenWindow(window, workspace, Saved: false, null, null, [], RestoresTabs: true));
        var other = Guid.NewGuid();
        app.Send(new OpenWindow(other, workspace, Saved: false, null, null, [], RestoresTabs: true));
        var (shown, hidden, quick) = (Guid.NewGuid(), Guid.NewGuid(), Guid.NewGuid());
        app.Send(new OpenPage(shown, workspace, first, TabId(session["spaces"]![0]!, 0), window));
        app.Send(new OpenPage(hidden, workspace, second, TabId(session["spaces"]![1]!, 0), window));
        app.Send(new OpenPage(quick, workspace, first, null, other));
        foreach (var page in new[] { shown, hidden, quick }) app.Report(engine, new PageCreated(page));
        // The window shows the second Space's tab, then the first's, so it returns to each.
        app.Send(new ShowTab(window, second, TabId(session["spaces"]![1]!, 0)));
        app.Send(new ShowTab(window, first, TabId(session["spaces"]![0]!, 0)));
        app.Drain();
        return new(app, engine, binding, workspace, window, other, first, second, shown, hidden, quick);
    }

    private static ScriptDialogQuestion Dialog(JavaScriptDialogKind kind, string message = "Continue?", string defaultText = "") =>
        new(kind, message, defaultText, "https://example.com:8443/form");

    /// A full path to `name` as the machine running the tests spells one: a
    /// POSIX path on the Mac, a drive path on Windows. The core accepts a
    /// destination only as a full path on the device it runs on.
    private static string HostFile(string name) => Path.Combine(Path.GetTempPath(), "Downloads", name);

    private static AuthenticationQuestion SignInQuestion(string url = "https://intranet.example/", int failures = 0) =>
        new(url, "intranet.example", 443, "Staff", AuthenticationScheme.Basic, IsProxy: false, failures);

    /// The display a surface carries, for the cases that show one.
    private static PromptDisplay DisplayOf(PromptSurface surface) => surface switch {
        ButtonPrompt button => button.Display,
        ScriptTextPrompt text => text.Display,
        SignInPrompt signIn => signIn.Display,
        AnchoredPermissionPrompt permission => permission.Display,
        ExtensionConsentPrompt consent => consent.Display,
        _ => throw new InvalidOperationException($"{surface} shows no display.")
    };

    /// Each button as what pressing it commits: the intent a commit sends,
    /// or the move itself, with whether it is the default, answers Escape and
    /// is destructive.
    private static IReadOnlyList<(object Commits, bool IsDefault, bool AnswersEscape, bool IsDestructive)> Buttons(PromptSurface surface) =>
        [.. DisplayOf(surface).Actions.Select(action => (action.Move is PromptCommitMove commit ? (object)commit.Intent : action.Move,
            action.IsDefault, action.AnswersEscape, action.IsDestructive))];

    /// A value's whole printed form, following records, lists and fixed sets,
    /// so two answers compare by what they hold and a secret can be searched
    /// for in everything an answer carries.
    private static string Printed(object? value) => value switch {
        null => "null",
        string text => $"\"{text}\"",
        byte[] bytes => Convert.ToBase64String(bytes),
        IEnumerable items => $"[{string.Join(", ", items.Cast<object?>().Select(Printed))}]",
        _ when value.GetType().IsPrimitive || value is Guid or Enum or DateTimeOffset or TimeSpan => value.ToString()!,
        _ when value.GetType().GetProperty("All", BindingFlags.Public | BindingFlags.Static) is not null
            && value.GetType().GetProperty("Name") is { } name => $"{value.GetType().Name}.{name.GetValue(value)}",
        _ => $"{value.GetType().Name} {{ {string.Join(", ", value.GetType().GetProperties(BindingFlags.Public | BindingFlags.Instance)
            .Where(property => property.GetIndexParameters().Length == 0)
            .Select(property => $"{property.Name} = {Printed(property.GetValue(value))}"))} }}"
    };

    #endregion

    #region Ownership

    [Fact]
    public void APromptIsListedOnlyInItsWindowWhileItsPageIsShownAndAnsweredOnlyFromThere() {
        using var desk = Desk();
        var (shown, hidden, quick) = (Guid.NewGuid(), Guid.NewGuid(), Guid.NewGuid());
        desk.App.Report(desk.Engine, new ScriptDialogOpened(shown, desk.Shown, Dialog(JavaScriptDialogKind.Confirm)));
        desk.App.Report(desk.Engine, new ScriptDialogOpened(hidden, desk.Hidden, Dialog(JavaScriptDialogKind.Confirm)));
        desk.App.Report(desk.Engine, new ScriptDialogOpened(quick, desk.Quick, Dialog(JavaScriptDialogKind.Confirm)));
        desk.App.Drain();

        // Each window lists what its own shown pages asked; the hidden page's question waits.
        Assert.Equal([shown], desk.Waiting(desk.Window));
        Assert.Equal([quick], desk.Waiting(desk.Other));
        var routed = Assert.Single(desk.Queue(desk.Window).Waiting);
        Assert.Equal((desk.Window, desk.First, (Guid?)desk.Shown), (routed.WindowId, routed.SpaceId, routed.PageId));

        // The other window may not answer it, and nothing changes.
        var commands = desk.Binding.Commands.Count;
        Assert.Equal(new PromptNotInWindow(shown, desk.Other),
            Refusal(desk.App, new AnswerWindowPrompt(desk.Other, new AnswerScriptDialog(shown, Accepted: true, Text: null))));
        Assert.Equal(commands, desk.Binding.Commands.Count);
        Assert.Equal([shown], desk.Waiting(desk.Window));

        // Showing the hidden page's Space lists its question, and hides the
        // other, which the window may no longer answer: it keeps waiting.
        desk.App.Send(new ShowSpace(desk.Window, desk.Second));
        Assert.Equal([hidden], desk.Waiting(desk.Window));
        commands = desk.Binding.Commands.Count;
        Assert.Equal(new PromptNotInWindow(shown, desk.Window),
            Refusal(desk.App, new AnswerWindowPrompt(desk.Window, new AnswerScriptDialog(shown, Accepted: true, Text: null))));
        Assert.Equal(commands, desk.Binding.Commands.Count);
        Assert.True(desk.App.Prompts.WaitingPrompts.ContainsKey(shown));

        // Its default button settles it once; a second answer is refused and reaches no engine.
        var accept = Buttons(Assert.Single(desk.Queue(desk.Window).Waiting).Surface).Single(button => button.IsDefault).Commits;
        Assert.Contains(new PromptSettled(hidden), desk.App.Send(Assert.IsAssignableFrom<Intent>(accept)));
        Assert.Equal(new SettleScriptDialog(hidden, Accepted: true, Text: null), desk.Binding.Commands[^1]);
        commands = desk.Binding.Commands.Count;
        Assert.Equal(new UnknownPrompt(hidden), Refusal(desk.App, Assert.IsAssignableFrom<Intent>(accept)));
        Assert.Equal(new UnknownPrompt(hidden), Refusal(desk.App, new AnswerScriptDialog(hidden, Accepted: false, Text: null)));
        Assert.Equal(commands, desk.Binding.Commands.Count);
        Assert.Empty(desk.Waiting(desk.Window));

        // The first Space's question waited, and is back once its page is.
        desk.App.Send(new ShowSpace(desk.Window, desk.First));
        Assert.Equal([shown], desk.Waiting(desk.Window));

        // Showing no tab in the Space hides it again, and it may not be
        // answered until its tab is shown, when it may.
        var tab = desk.App.Pages.Hosted(desk.Shown)!.TabId;
        desk.App.Send(new ShowTab(desk.Window, desk.First, null));
        Assert.Empty(desk.Waiting(desk.Window));
        commands = desk.Binding.Commands.Count;
        Assert.Equal(new PromptNotInWindow(shown, desk.Window),
            Refusal(desk.App, new AnswerWindowPrompt(desk.Window, new AnswerScriptDialog(shown, Accepted: true, Text: null))));
        Assert.Equal(commands, desk.Binding.Commands.Count);
        desk.App.Send(new ShowTab(desk.Window, desk.First, tab));
        Assert.Contains(new PromptSettled(shown),
            desk.App.Send(new AnswerWindowPrompt(desk.Window, new AnswerScriptDialog(shown, Accepted: false, Text: null))));
        Assert.Equal(new SettleScriptDialog(shown, Accepted: false, Text: null), desk.Binding.Commands[^1]);
    }

    [Fact]
    public void APreparedCloseCanAskAboutAHiddenTabOnlyInItsOwningWindow() {
        using var desk = Desk(DevicePlatform.Windows);
        var request = Guid.NewGuid();
        var alert = Guid.NewGuid();
        var leave = Guid.NewGuid();
        desk.App.Report(desk.Engine, new ScriptDialogOpened(alert, desk.Hidden, Dialog(JavaScriptDialogKind.Alert)));
        desk.App.Report(desk.Engine, new ScriptDialogOpened(leave, desk.Hidden, Dialog(JavaScriptDialogKind.BeforeUnload)));
        desk.App.Drain();

        Assert.Empty(desk.Waiting(desk.Window));
        Assert.Contains(new ClosePageAsked(desk.Hidden), desk.App.Send(new PrepareToClosePages(request, [desk.Hidden])));
        Assert.Equal(new CheckBeforeUnload(desk.Hidden), desk.Binding.Commands[^1]);
        Assert.Equal([leave], desk.Waiting(desk.Window));
        Assert.Empty(desk.Waiting(desk.Other));
        var answer = new AnswerScriptDialog(leave, Accepted: false, Text: null);
        Assert.Equal(new PromptNotInWindow(leave, desk.Other), Refusal(desk.App, new AnswerWindowPrompt(desk.Other, answer)));
        Assert.Contains(new PromptSettled(leave), desk.App.Send(new AnswerWindowPrompt(desk.Window, answer)));
        Assert.Equal(new SettleScriptDialog(leave, Accepted: false, Text: null), desk.Binding.Commands[^1]);
        desk.App.Report(desk.Engine, new BeforeUnloadAnswered(desk.Hidden, Proceeds: false));
        Assert.Contains(new CloseReady(request, Allowed: false), desk.App.Drain());
        Assert.Empty(desk.Waiting(desk.Window));
    }

    [Fact]
    public void AHiddenPageCanPrepareItsOwnQuestionButAnotherPageCannotReadIt() {
        using var desk = Desk();
        var prompt = Guid.NewGuid();
        desk.App.Report(desk.Engine, new ScriptDialogOpened(prompt, desk.Hidden, Dialog(JavaScriptDialogKind.Confirm)));
        Assert.Empty(desk.Waiting(desk.Window));
        var question = new PreparedPagePrompt(desk.Hidden, prompt);
        Assert.IsType<ButtonPrompt>(desk.App.Query(question));
        Assert.Equal(new UnknownPrompt(prompt),
            Assert.Throws<Rejected>(() => desk.App.Query(question with { PageId = desk.Shown })).Rejection);

        desk.App.Report(desk.Engine, new PromptWithdrawn(prompt));

        Assert.Equal(new UnknownPrompt(prompt), Assert.Throws<Rejected>(() => desk.App.Query(question)).Rejection);
    }

    [Theory]
    [InlineData("desktop")]
    [InlineData("mobile")]
    public void AnApplePageCanPrepareAndAnswerItsQuestionAfterMoving(string platform) {
        using var desk = Desk(DevicePlatform.Named(platform));
        var space = Guid.NewGuid();
        desk.App.Send(new AddSubSpace(desk.Workspace, desk.Window, space, desk.Second));
        var prompt = Guid.NewGuid();
        var question = new PreparedPagePrompt(desk.Hidden, prompt);
        var answer = new AnswerScriptDialog(prompt, Accepted: true, Text: null);
        desk.App.Report(desk.Engine, new ScriptDialogOpened(prompt, desk.Hidden, Dialog(JavaScriptDialogKind.Confirm)));
        Assert.IsType<ButtonPrompt>(desk.App.Query(question));

        var movedSpace = desk.App.Send(new MovePage(desk.Hidden, desk.Workspace, space, null, desk.Window));
        Assert.DoesNotContain(new PromptSettled(prompt), movedSpace);
        Assert.IsType<ButtonPrompt>(desk.App.Query(question));

        var movedWindow = desk.App.Send(new MovePage(desk.Hidden, desk.Workspace, space, null, desk.Other));
        Assert.DoesNotContain(new PromptSettled(prompt), movedWindow);
        var display = Assert.IsType<ButtonPrompt>(desk.App.Query(question)).Display;
        var action = Assert.Single(display.Actions, action => action.IsDefault);
        var move = Assert.IsType<PromptCommitMove>(action.Move);
        Assert.Equal(new AnswerWindowPrompt(desk.Other, answer), move.Intent);
        Assert.Equal(new UnknownPrompt(prompt),
            Assert.Throws<Rejected>(() => desk.App.Query(question with { PageId = desk.Shown })).Rejection);

        Assert.Contains(new PromptSettled(prompt), desk.App.Send(answer));
        Assert.Equal(new UnknownPrompt(prompt), Refusal(desk.App, answer));
        Assert.Equal(new SettleScriptDialog(prompt, Accepted: true, Text: null),
            Assert.Single(desk.Binding.Commands.OfType<SettleScriptDialog>()));
    }

    /// A page's question settles once when its page goes. On Windows a page
    /// that moves to another window or Space has its question refused to its
    /// engine once; on the Mac, iPhone and iPad it goes on waiting exactly as
    /// before the core described prompts: nothing settles, the engine hears
    /// nothing, and the page's own answer still settles it.
    [Theory]
    [InlineData("windows", true)]
    [InlineData("desktop", false)]
    [InlineData("mobile", false)]
    public void APromptWhosePageGoesSettlesOnceAndOneWhosePageMovesIsRefusedOnlyOnWindows(string platform, bool refuses) {
        using var desk = Desk(DevicePlatform.Named(platform));
        int Settles(Guid prompt) => desk.Binding.Commands.Count(command => command is SettleScriptDialog settle && settle.PromptId == prompt);
        void Moved(Guid prompt, IReadOnlyList<Change> changes, int commandsBefore) {
            if (refuses) {
                Assert.Single(changes.OfType<PromptSettled>(), settled => settled.PromptId == prompt);
                Assert.Equal(commandsBefore + 1, desk.Binding.Commands.Count);
                Assert.Equal(new SettleScriptDialog(prompt, Accepted: false, Text: null), desk.Binding.Commands[^1]);
                desk.App.Send(new ShowSpace(desk.Other, desk.First));
                Assert.Equal(1, Settles(prompt));
                Assert.Equal(new UnknownPrompt(prompt), Refusal(desk.App,
                    new AnswerWindowPrompt(desk.Window, new AnswerScriptDialog(prompt, Accepted: true, Text: null))));
                return;
            }
            Assert.DoesNotContain(changes, change => change is PromptSettled);
            Assert.Equal(commandsBefore, desk.Binding.Commands.Count);
            desk.App.Send(new ShowSpace(desk.Other, desk.First));
            Assert.Equal(0, Settles(prompt));
            Assert.Contains(new PromptSettled(prompt), desk.App.Send(new AnswerScriptDialog(prompt, Accepted: true, Text: null)));
            Assert.Equal(new SettleScriptDialog(prompt, Accepted: true, Text: null), desk.Binding.Commands[^1]);
            Assert.Equal(1, Settles(prompt));
        }

        // A page that closes takes its question with it: it settles once, and
        // its engine, which closes the page, hears nothing more.
        var closing = Guid.NewGuid();
        desk.App.Report(desk.Engine, new ScriptDialogOpened(closing, desk.Quick, Dialog(JavaScriptDialogKind.Alert)));
        desk.App.Drain();
        Assert.Equal([closing], desk.Waiting(desk.Other));
        var released = desk.App.Send(new ReleasePage(desk.Quick, KeepsState: false));
        Assert.Single(released.OfType<PromptSettled>(), settled => settled.PromptId == closing);
        Assert.Equal(0, Settles(closing));
        Assert.Empty(desk.Waiting(desk.Other));

        // A page that moves to another window.
        var moving = Guid.NewGuid();
        desk.App.Report(desk.Engine, new ScriptDialogOpened(moving, desk.Shown, Dialog(JavaScriptDialogKind.Prompt, defaultText: "draft")));
        desk.App.Drain();
        var commands = desk.Binding.Commands.Count;
        Moved(moving, desk.App.Send(new MovePage(desk.Shown, desk.Workspace, desk.First, desk.App.Pages.Hosted(desk.Shown)!.TabId,
            desk.Other)), commands);
        Assert.Empty(desk.Waiting(desk.Window));

        // A page that moves to another Space of its profile.
        var member = Guid.NewGuid();
        desk.App.Send(new AddSubSpace(desk.Workspace, desk.Window, member, desk.Second));
        var spaceMove = Guid.NewGuid();
        desk.App.Report(desk.Engine, new ScriptDialogOpened(PromptId: spaceMove, PageId: desk.Hidden,
            Question: Dialog(JavaScriptDialogKind.BeforeUnload, message: "")));
        desk.App.Drain();
        commands = desk.Binding.Commands.Count;
        Moved(spaceMove, desk.App.Send(new MovePage(desk.Hidden, desk.Workspace, member, null, desk.Window)), commands);
    }

    #endregion

    #region Before unload

    [Theory]
    [InlineData("windows", false)]
    [InlineData("windows", true)]
    [InlineData("desktop", false)]
    [InlineData("desktop", true)]
    [InlineData("mobile", false)]
    [InlineData("mobile", true)]
    public void ABeforeUnloadDialogWaitsThroughProvisionalStateAndSettlesTheNavigationOnce(string platform, bool leaves) {
        var device = DevicePlatform.Named(platform);
        using var desk = Desk(platform: device, kind: EngineKind.Chromium);
        const string source = "https://example.com/form";
        const string next = "https://example.net/next";
        var document = Showing(source);
        var pending = document with { Url = next, PendingUrl = next };
        desk.App.Report(desk.Engine, new NavigationCommitted(PageId: desk.Shown, Url: source, SameDocument: false));
        desk.App.Report(desk.Engine, new NavigationFinished(PageId: desk.Shown, Url: source, Title: "Draft"));
        desk.App.Report(desk.Engine, new PageStateChanged(PageId: desk.Shown, Snapshot: document));
        desk.App.Send(new Navigate(PageId: desk.Shown, Input: next));
        Assert.Equal(new LoadPage(PageId: desk.Shown, Url: next), desk.Binding.Commands[^1]);

        // A typed load can publish its pending address before or in the same
        // flush as the dialog. The binding drains events before due snapshots.
        // The navigation starts after the renderer gets permission to leave.
        var prompt = Guid.NewGuid();
        desk.App.Report(desk.Engine, new ScriptDialogOpened(PromptId: prompt, PageId: desk.Shown,
            Question: new ScriptDialogQuestion(Kind: JavaScriptDialogKind.BeforeUnload, Message: "", DefaultText: "", SourceUrl: source)));
        desk.App.Report(desk.Engine, new PageStateChanged(PageId: desk.Shown, Snapshot: pending));
        Assert.Contains(desk.App.Drain(), change => change is ScriptDialogAsked asked && asked.PromptId == prompt);
        Assert.Equal([prompt], desk.Waiting(desk.Window));
        Assert.Empty(desk.Waiting(desk.Other));

        var tab = desk.App.Pages.Hosted(desk.Shown)!.TabId;
        desk.App.Send(new ShowTab(WindowId: desk.Window, SpaceId: desk.First, TabId: null));
        Assert.Empty(desk.Waiting(desk.Window));
        desk.App.Send(new ShowTab(WindowId: desk.Window, SpaceId: desk.First, TabId: tab));
        Assert.Equal([prompt], desk.Waiting(desk.Window));
        Assert.DoesNotContain(desk.Binding.Commands, command => command is SettleScriptDialog);

        var answer = new AnswerScriptDialog(PromptId: prompt, Accepted: leaves, Text: null);
        Intent commit = device == DevicePlatform.Windows ? new AnswerWindowPrompt(WindowId: desk.Window, Answer: answer) : answer;
        Assert.Contains(new PromptSettled(PromptId: prompt), desk.App.Send(commit));
        Assert.Equal(new SettleScriptDialog(PromptId: prompt, Accepted: leaves, Text: null),
            Assert.Single(desk.Binding.Commands.OfType<SettleScriptDialog>()));
        Assert.Equal(new UnknownPrompt(PromptId: prompt), Refusal(desk.App, commit));
        Assert.Empty(desk.Waiting(desk.Window));

        if (leaves) {
            desk.App.Report(desk.Engine, new NavigationStarted(PageId: desk.Shown, Url: next, SameDocument: false));
            desk.App.Report(desk.Engine, new NavigationCommitted(PageId: desk.Shown, Url: next, SameDocument: false));
            desk.App.Report(desk.Engine, new PageStateChanged(PageId: desk.Shown, Snapshot: Showing(next)));
        }
        Assert.Equal(leaves ? next : source, desk.App.Pages.Hosted(desk.Shown)!.DocumentAddress);
    }

    [Theory]
    [InlineData("windows", true)]
    [InlineData("desktop", false)]
    [InlineData("mobile", false)]
    public void AReplacementBeforeUnloadDialogSurvivesTheOldWithdrawalAndOnlyWindowsRefusesItWhenItsWindowCloses(
        string platform, bool refuses) {
        using var desk = Desk(platform: DevicePlatform.Named(platform), kind: EngineKind.Chromium);
        var (first, second) = (Guid.NewGuid(), Guid.NewGuid());
        var question = Dialog(JavaScriptDialogKind.BeforeUnload, message: "");
        desk.App.Report(desk.Engine, new NavigationCommitted(PageId: desk.Shown, Url: question.SourceUrl, SameDocument: false));
        desk.App.Send(new Navigate(PageId: desk.Shown, Input: "https://example.com/first"));
        desk.App.Report(desk.Engine, new ScriptDialogOpened(PromptId: first, PageId: desk.Shown, Question: question));
        Assert.Equal([first], desk.Waiting(desk.Window));

        desk.App.Send(new Navigate(PageId: desk.Shown, Input: "https://example.com/second"));
        Assert.Equal([first], desk.Waiting(desk.Window));
        desk.App.Report(desk.Engine, new PromptWithdrawn(PromptId: first));
        desk.App.Report(desk.Engine, new ScriptDialogOpened(PromptId: second, PageId: desk.Shown, Question: question));
        Assert.Single(desk.App.Drain().OfType<PromptSettled>(), settled => settled.PromptId == first);
        Assert.Equal([second], desk.Waiting(desk.Window));
        Assert.DoesNotContain(desk.Binding.Commands, command => command is SettleScriptDialog);

        var closed = desk.App.Send(new CloseWindow(WindowId: desk.Window));
        var refusal = new SettleScriptDialog(PromptId: second, Accepted: false, Text: null);
        Assert.Equal(refuses, closed.Contains(new PromptSettled(PromptId: second)));
        Assert.Equal(refuses ? [refusal] : [], desk.Binding.Commands.OfType<SettleScriptDialog>());
        var answer = new AnswerScriptDialog(PromptId: second, Accepted: true, Text: null);
        if (refuses) {
            Assert.Equal(new UnknownPrompt(PromptId: second),
                Refusal(desk.App, new AnswerWindowPrompt(WindowId: desk.Other, Answer: answer)));
            Assert.Equal(refusal, Assert.Single(desk.Binding.Commands.OfType<SettleScriptDialog>()));
        } else {
            Assert.IsType<ButtonPrompt>(desk.App.Query(new PreparedPagePrompt(desk.Shown, second)));
            Assert.Contains(new PromptSettled(PromptId: second), desk.App.Send(answer));
            Assert.Equal(new SettleScriptDialog(PromptId: second, Accepted: true, Text: null),
                Assert.Single(desk.Binding.Commands.OfType<SettleScriptDialog>()));
        }
    }

    #endregion

    #region Descriptions

    [Fact]
    public void EachScriptDialogOffersTheMacsButtonsInOrderAndWhatEachCommits() {
        using var desk = Desk();
        (Guid Prompt, PromptSurface Surface, IReadOnlyList<(object, bool, bool, bool)> Buttons) Asked(JavaScriptDialogKind kind) {
            var prompt = Guid.NewGuid();
            desk.App.Report(desk.Engine, new ScriptDialogOpened(prompt, desk.Shown, Dialog(kind)));
            var surface = desk.Queue(desk.Window).Waiting.Single(waiting => waiting.PromptId == prompt).Surface;
            return (prompt, surface, Buttons(surface));
        }
        AnswerWindowPrompt Answer(Guid prompt, bool accepted) => new(desk.Window, new AnswerScriptDialog(prompt, accepted, Text: null));

        // An alert's one button is its default and its Escape.
        var alert = Asked(JavaScriptDialogKind.Alert);
        Assert.IsType<ButtonPrompt>(alert.Surface);
        Assert.Equal([(Answer(alert.Prompt, true), true, true, false)], alert.Buttons);

        // A confirmation: OK accepts by default, Cancel declines on Escape.
        var confirm = Asked(JavaScriptDialogKind.Confirm);
        Assert.Equal([(Answer(confirm.Prompt, true), true, false, false), (Answer(confirm.Prompt, false), false, true, false)],
            confirm.Buttons);

        // Leaving a page: Leave Page by default, Stay on Page on Escape, drawn as a warning.
        var leave = Asked(JavaScriptDialogKind.BeforeUnload);
        Assert.Equal([(Answer(leave.Prompt, true), true, false, false), (Answer(leave.Prompt, false), false, true, false)], leave.Buttons);
        Assert.True(DisplayOf(leave.Surface).Warns);

        // A prompt's OK sends the field from the platform; Cancel declines on Escape.
        var text = Asked(JavaScriptDialogKind.Prompt);
        Assert.IsType<ScriptTextPrompt>(text.Surface);
        Assert.Equal([(new PromptSubmitTextMove(desk.Window, text.Prompt), true, false, false),
            ((object)Answer(text.Prompt, false), false, true, false)], text.Buttons);
    }

    [Fact]
    public void ASignInAndAPermissionRequestOfferTheMacsButtonsAndWhatEachCommits() {
        using var desk = Desk();
        var (signIn, permission) = (Guid.NewGuid(), Guid.NewGuid());
        var origin = new SiteOrigin("https", "meet.example", 443);
        desk.App.Report(desk.Engine, new AuthenticationChallenged(signIn, desk.Shown, SignInQuestion("http://intranet.example/", failures: 1)));
        desk.App.Report(desk.Engine, new PermissionRequested(permission, desk.Shown,
            new PermissionQuestion(SitePermission.Camera, origin, new SiteOrigin("https", "host.example", 443))));
        var waiting = desk.Queue(desk.Window).Waiting;
        Assert.Equal([signIn, permission], waiting.Select(prompt => prompt.PromptId));

        // Sign In sends the fields by default; Cancel answers no credential on Escape.
        var signInSurface = Assert.IsType<SignInPrompt>(waiting[0].Surface);
        Assert.Equal([(new PromptSubmitSignInMove(desk.Window, signIn), true, false, false),
            ((object)new AnswerWindowPrompt(desk.Window, new AnswerAuthentication(signIn, Credential: null)), false, true, false)],
            Buttons(signInSurface));
        Assert.True(signInSurface.Display.Warns);

        // Deny then Allow, each for the platform to finish with its remember
        // choice and the system's consent; neither is pressed by Return or Escape.
        var request = Assert.IsType<AnchoredPermissionPrompt>(waiting[1].Surface);
        Assert.Equal(desk.Shown, request.PageId);
        Assert.True(request.Remembers);
        Assert.Equal([(new PromptSubmitPermissionMove(desk.Window, permission, Grants: false), false, false, false),
            ((object)new PromptSubmitPermissionMove(desk.Window, permission, Grants: true), false, false, false)], Buttons(request));
        Assert.All(request.Display.Actions, action => Assert.NotNull(action.AccessibilityTitle));

        // The platform's answer for the window settles it as the existing answer does.
        desk.App.Send(new AnswerWindowPrompt(desk.Window, new AnswerPermission(permission, Grants: true, Remembers: false)));
        Assert.Equal(new SettlePermission(permission, Grants: true, Remembers: false), desk.Binding.Commands[^1]);
    }

    [Fact]
    public void ADownloadsQuestionsOfferTheMacsButtonsAndOutliveItsPage() {
        using var desk = Desk();
        var profile = ProfileOf(desk.App, desk.Workspace, desk.First);

        // A dangerous download asked about before its place: Download by default, Cancel on Escape.
        var risky = Destination(Guid.NewGuid(), Transfer(profile, desk.Shown), "setup.pkg", userInitiated: false) with {
            Facts = new DownloadRiskFacts("setup.pkg", "setup.pkg", null, ExtensionRunsCode: true, MimeTypeRunsCode: false, TypesRelated: null)
        };
        desk.App.Report(desk.Engine, risky);
        var proceed = Assert.Single(desk.Queue(desk.Window).Waiting);
        Assert.Equal((desk.Window, desk.First, (Guid?)null), (proceed.WindowId, proceed.SpaceId, proceed.PageId));
        Assert.Equal([(new AnswerWindowPrompt(desk.Window, new AnswerDownloadApproval(proceed.PromptId, Approved: true)), true, false, false),
            ((object)new AnswerWindowPrompt(desk.Window, new AnswerDownloadApproval(proceed.PromptId, Approved: false)), false, true, false)],
            Buttons(proceed.Surface));
        Assert.Empty(desk.Waiting(desk.Other));

        // A question no page owns is shown while its window shows its Space.
        desk.App.Send(new ShowSpace(desk.Window, desk.Second));
        Assert.Empty(desk.Waiting(desk.Window));
        Assert.Equal(new PromptNotInWindow(proceed.PromptId, desk.Window), Refusal(desk.App,
            new AnswerWindowPrompt(desk.Window, new AnswerDownloadApproval(proceed.PromptId, Approved: true))));
        desk.App.Send(new ShowSpace(desk.Window, desk.First));

        // Going on asks where its file goes, through the platform's chooser.
        desk.App.Send(Assert.IsAssignableFrom<Intent>(Buttons(proceed.Surface)[0].Commits));
        var destination = Assert.Single(desk.Queue(desk.Window).Waiting);
        Assert.Equal(new FileDestinationPrompt(desk.App.Downloads.Ledger.Items[0].Id, "setup.pkg", AsksWhereToSave: false),
            destination.Surface);
        // A destination that names no file is refused, and the question waits on.
        var commands = desk.Binding.Commands.Count;
        Assert.Equal(new InvalidDownloadDestination(destination.PromptId), Refusal(desk.App,
            new AnswerWindowPrompt(desk.Window, new AnswerDownloadDestination(destination.PromptId, "setup.pkg"))));
        Assert.Equal(commands, desk.Binding.Commands.Count);
        Assert.Equal([destination.PromptId], desk.Waiting(desk.Window));
        var kept = HostFile("setup.pkg");
        desk.App.Send(new AnswerWindowPrompt(desk.Window, new AnswerDownloadDestination(destination.PromptId, kept)));
        Assert.Equal(new SettleDownloadDestination(destination.PromptId, kept), desk.Binding.Commands[^1]);

        // Its page goes; a warning about the file still asks in its window:
        // Cancel first and by default, Keep Download second.
        desk.App.Send(new ReleasePage(desk.Shown, KeepsState: false));
        desk.App.Report(desk.Engine, new EngineDownloadChanged(Transfer(profile, desk.Shown, EngineDownloadState.AwaitingApproval,
            warning: EngineDownloadWarning.UncommonContent, token: "uncommon")));
        var keep = Assert.Single(desk.Queue(desk.Window).Waiting);
        Assert.Equal([(new AnswerWindowPrompt(desk.Window, new AnswerDownloadApproval(keep.PromptId, Approved: false)), true, true, false),
            ((object)new AnswerWindowPrompt(desk.Window, new AnswerDownloadApproval(keep.PromptId, Approved: true)), false, false, false)],
            Buttons(keep.Surface));
        Assert.Equal(new PromptNotInWindow(keep.PromptId, desk.Other),
            Refusal(desk.App, new AnswerWindowPrompt(desk.Other, new AnswerDownloadApproval(keep.PromptId, Approved: true))));
    }

    [Fact]
    public void RemovingAnExtensionAsksInTheMacsWordsAndRemoveCommitsTheExistingChange() {
        var (app, chromium, binding, workspace, first, _, firstProfile, _) = ExtensionHost();
        using var disposal = app;
        Assert.Equal(new UnknownExtension("reader"), Assert.Throws<Rejected>(() =>
            app.Query(new ExtensionRemovalQuestion(first, EngineKind.Chromium, "reader"))).Rejection);
        app.Report(chromium, new ExtensionsListed(firstProfile, [Installed("reader"), Installed("managed", changeable: false)]));
        Assert.Equal(new ExtensionNotChangeable("managed"), Assert.Throws<Rejected>(() =>
            app.Query(new ExtensionRemovalQuestion(first, EngineKind.Chromium, "managed"))).Rejection);

        // Remove is destructive and pressed by neither key; Cancel only closes, on Escape.
        var question = Assert.IsType<ButtonPrompt>(app.Query(new ExtensionRemovalQuestion(first, EngineKind.Chromium, "reader")));
        Assert.Equal(PromptLabel.RemovedFromSpace, Assert.IsType<PromptNamedText>(Assert.Single(question.Display.Paragraphs)).Label);
        Assert.Equal([(new ChangeExtension(first, EngineKind.Chromium, "reader", ExtensionChange.Remove), false, false, true),
            ((object)new PromptDismissMove(), false, true, false)], Buttons(question));
        app.Send(Assert.IsAssignableFrom<Intent>(Buttons(question)[0].Commits));
        Assert.Equal(new ChangeEngineExtension(firstProfile, "reader", ExtensionChange.Remove), binding.Commands[^1]);

        // A Space whose profile another Space of its group shares says the removal reaches them all.
        app.Send(new AddSubSpace(workspace, Guid.NewGuid(), Guid.NewGuid(), first));
        Assert.Equal(PromptLabel.RemovedFromGroup, Assert.IsType<PromptNamedText>(Assert.Single(Assert.IsType<ButtonPrompt>(
            app.Query(new ExtensionRemovalQuestion(first, EngineKind.Chromium, "reader"))).Display.Paragraphs)).Label);
    }

    #endregion

    #region Secrets

    [Fact]
    public void WhatThePersonTypesReachesOnlyTheEngineCommandThatCarriesIt() {
        const string user = "marker-user-5d1e", password = "marker-pass-93c7", typed = "marker-typed-27aa";
        using var desk = Desk();
        var published = new List<Change>();
        var answers = new List<string>();
        var refusals = new List<Rejection>();
        void Read() {
            published.AddRange(desk.App.Drain());
            answers.Add(Printed(desk.Queue(desk.Window)));
        }
        var (signIn, text) = (Guid.NewGuid(), Guid.NewGuid());
        desk.App.Report(desk.Engine, new AuthenticationChallenged(signIn, desk.Shown, SignInQuestion()));
        desk.App.Report(desk.Engine, new ScriptDialogOpened(text, desk.Shown, Dialog(JavaScriptDialogKind.Prompt, defaultText: "")));
        Read();
        var credential = new AuthenticationCredential(user, password);

        // A refused answer names neither, nor does the credential's own text.
        refusals.Add(Refusal(desk.App, new AnswerWindowPrompt(desk.Other, new AnswerAuthentication(signIn, credential))));
        refusals.Add(Refusal(desk.App, new AnswerWindowPrompt(desk.Other, new AnswerScriptDialog(text, Accepted: true, typed))));
        Read();
        published.AddRange(desk.App.Send(new AnswerWindowPrompt(desk.Window, new AnswerAuthentication(signIn, credential))));
        published.AddRange(desk.App.Send(new AnswerWindowPrompt(desk.Window, new AnswerScriptDialog(text, Accepted: true, typed))));
        Read();
        refusals.Add(Refusal(desk.App, new AnswerWindowPrompt(desk.Window, new AnswerAuthentication(signIn, credential))));
        refusals.Add(Refusal(desk.App, new AnswerWindowPrompt(desk.Window, new AnswerScriptDialog(text, Accepted: true, typed))));
        Read();

        // Printing any record that holds what the person typed or chose,
        // the window's wrapper around an answer too, prints none of it.
        const string path = "/Users/marker-path-41c8/report.pdf";
        object[] holders = [
            credential,
            new AnswerAuthentication(signIn, credential),
            new SettleAuthentication(signIn, credential),
            new AnswerScriptDialog(text, Accepted: true, typed),
            new SettleScriptDialog(text, Accepted: true, typed),
            new AnswerDownloadDestination(Guid.NewGuid(), path),
            new SettleDownloadDestination(Guid.NewGuid(), path),
            new AnswerWindowPrompt(desk.Window, new AnswerAuthentication(signIn, credential)),
            new AnswerWindowPrompt(desk.Window, new AnswerScriptDialog(text, Accepted: true, typed)),
            new AnswerWindowPrompt(desk.Window, new AnswerDownloadDestination(Guid.NewGuid(), path))
        ];
        foreach (var marker in new[] { user, password, typed, path }) {
            Assert.DoesNotContain(published, change => Printed(change).Contains(marker, StringComparison.Ordinal));
            Assert.DoesNotContain(answers, answer => answer.Contains(marker, StringComparison.Ordinal));
            Assert.DoesNotContain(refusals, refusal => Printed(refusal).Contains(marker, StringComparison.Ordinal));
            Assert.All(holders, holder => Assert.DoesNotContain(marker, holder.ToString(), StringComparison.Ordinal));
            Assert.All(desk.Binding.Commands, command => Assert.DoesNotContain(marker, command.ToString(), StringComparison.Ordinal));
        }
        // Only the commands that carry the answers to the engine hold them.
        var carrying = desk.Binding.Commands.Where(command =>
            new[] { user, password, typed }.Any(marker => Printed(command).Contains(marker, StringComparison.Ordinal))).ToList();
        Assert.Equal([new SettleAuthentication(signIn, credential), (EngineCommand)new SettleScriptDialog(text, Accepted: true, typed)],
            carrying);
    }

    #endregion

    #region Extension reviews

    /// An extension host with a window over its workspace showing a store
    /// listing's page on Chromium in the first Space.
    private static (OhmApp App, Engine Chromium, RecordingEngine Binding, Guid Workspace, Guid Window, Guid First, Guid Second,
        Guid FirstProfile, Guid SecondProfile, Guid Listing) ReviewHost(DevicePlatform? platform = null, string? copyName = null) {
        var (app, chromium, binding, workspace, first, second, firstProfile, secondProfile) = ExtensionHost(platform, copyName);
        var window = Guid.NewGuid();
        app.Send(new OpenWindow(window, workspace, Saved: false, null, null, [], RestoresTabs: true));
        var listing = Guid.NewGuid();
        app.Send(new OpenPage(listing, workspace, first, null, window));
        app.Report(chromium, new PageCreated(listing));
        app.Report(chromium, new ExtensionsListed(firstProfile, []));
        app.Report(chromium, new ExtensionsListed(secondProfile, []));
        app.Drain();
        return (app, chromium, binding, workspace, window, first, second, firstProfile, secondProfile, listing);
    }

    [Fact]
    public void AReviewIsCanceledWhenItsListingGoesBeforeConsentAndFinishesAfterIt() {
        var (app, chromium, binding, workspace, window, first, second, firstProfile, secondProfile, listing) = ReviewHost();
        using var disposal = app;
        var question = new ExtensionInstallQuestion("reader", "Reader", "2.1", "Reads aloud.", ["Read your history"], Icon: null,
            CanWithholdSiteAccess: true, WithholdsSiteAccess: false);

        // A listing page in another window may not start the review here.
        var elsewhere = Guid.NewGuid();
        app.Send(new OpenWindow(elsewhere, workspace, Saved: false, null, null, [], RestoresTabs: true));
        Assert.Equal(new ExtensionReviewPageMismatch(listing), Refusal(app,
            new BeginExtensionReview(Guid.NewGuid(), elsewhere, first, listing, EngineKind.Chromium, "reader", [])));

        // Before consent, the listing going cancels the install.
        var canceled = Guid.NewGuid();
        app.Send(new BeginExtensionReview(canceled, window, first, listing, EngineKind.Chromium, "reader", []));
        var review = Assert.Single(app.Query(new WindowPromptQueue(window)).Reviews);
        Assert.Equal((window, first, (Guid?)listing, ExtensionInstallStage.Downloading),
            (review.WindowId, review.SpaceId, review.PageId, review.Install.Stage));
        Assert.Empty(app.Query(new WindowPromptQueue(elsewhere)).Reviews);
        // Downloading, then preparing the package, the review offers only Cancel.
        Assert.Equal(ExtensionReviewLabel.Downloading, Assert.IsType<ExtensionReviewLabelText>(Assert.Single(review.Display.Paragraphs)).Label);
        Assert.Equal([((object)new CancelExtensionReview(window, canceled), false, true, false)], Buttons(new ButtonPrompt(review.Display)));
        app.Report(chromium, new ExtensionDownloaded(canceled));
        Assert.Equal(ExtensionReviewLabel.Preparing, Assert.IsType<ExtensionReviewLabelText>(Assert.Single(
            Assert.Single(app.Query(new WindowPromptQueue(window)).Reviews).Display.Paragraphs)).Label);
        var asked = Guid.NewGuid();
        app.Report(chromium, new ExtensionInstallRequested(asked, canceled, question));
        app.Drain();
        var consent = Assert.IsType<ExtensionConsentPrompt>(Assert.Single(app.Query(new WindowPromptQueue(window)).Waiting).Surface);
        Assert.Equal([(new CancelExtensionReview(window, canceled), false, true, false),
            ((object)new PromptSubmitConsentMove(window, asked), true, false, false)], Buttons(consent));
        Assert.Equal([second], consent.Copies.SpaceIds);
        Assert.Equal([new PromptLiteralText("Read your history")], consent.Access);
        Assert.NotNull(consent.WithholdLabel);
        // While it asks, the review shows its consent's buttons.
        Assert.Equal(Buttons(consent), Buttons(new ButtonPrompt(Assert.Single(app.Query(new WindowPromptQueue(window)).Reviews).Display)));
        var ended = app.Send(new ReleasePage(listing, KeepsState: false));
        Assert.Equal(new SettleExtensionInstall(asked, Accepted: false, WithholdsSiteAccess: false),
            binding.Commands.OfType<SettleExtensionInstall>().Last());
        Assert.Equal(ExtensionInstallFailure.Canceled, Assert.Single(ended.OfType<ExtensionInstallChanged>()).Install.Failure);
        Assert.Empty(app.Query(new WindowPromptQueue(window)).Reviews);

        // After consent, the copies the person chose finish without the listing.
        var listingAgain = Guid.NewGuid();
        app.Send(new OpenPage(listingAgain, workspace, first, null, window));
        app.Report(chromium, new PageCreated(listingAgain));
        var install = Guid.NewGuid();
        app.Send(new BeginExtensionReview(install, window, first, listingAgain, EngineKind.Chromium, "reader", []));
        app.Report(chromium, new ExtensionDownloaded(install));
        var consenting = Guid.NewGuid();
        app.Report(chromium, new ExtensionInstallRequested(consenting, install, question));
        app.Drain();
        app.Send(new AnswerWindowPrompt(window, new AnswerExtensionInstall(consenting, Accepted: true, WithholdsSiteAccess: true, [second])));
        Assert.Empty(Assert.Single(app.Query(new WindowPromptQueue(window)).Reviews).Display.Actions);
        app.Send(new ReleasePage(listingAgain, KeepsState: false));
        app.Report(chromium, new ExtensionInstalled(install, firstProfile));
        Assert.Equal(new InstallExtensionPackage(install, secondProfile), binding.Commands[^1]);

        // A copy that asks for more access than the person consented to is declined.
        var wider = Guid.NewGuid();
        app.Report(chromium, new ExtensionInstallRequested(wider, install,
            question with { Permissions = ["Read your history", "Change data on sites"] }));
        Assert.Equal(new SettleExtensionInstall(wider, Accepted: false, WithholdsSiteAccess: true), binding.Commands[^1]);
        Assert.DoesNotContain(app.Drain(), change => change is ExtensionInstallAsked);
        Assert.Empty(app.Query(new WindowPromptQueue(window)).Waiting);
    }

    #endregion

    #region Refreshing

    [Fact]
    public void TheQueueChangesWithEachChangeItNamesAndNotWithOthers() {
        using var desk = Desk();
        var names = typeof(WindowPromptQueue).GetCustomAttribute<RefreshedByAttribute>()!.Changes.ToHashSet();
        var proven = new HashSet<Type>();
        var before = Printed(desk.Queue(desk.Window));
        void Step(Type proving, Func<IReadOnlyList<Change>> act) {
            var changes = act();
            var after = Printed(desk.Queue(desk.Window));
            Assert.Contains(changes, change => change.GetType() == proving);
            Assert.NotEqual(before, after);
            // No other change the query names arrived with it, so this one alone refreshes it.
            Assert.All(changes.Where(change => change.GetType() != proving), change => Assert.DoesNotContain(change.GetType(), names));
            proven.Add(proving);
            before = after;
        }
        IReadOnlyList<Change> Reported(EngineEvent report) {
            desk.App.Report(desk.Engine, report);
            return desk.App.Drain();
        }
        var profile = ProfileOf(desk.App, desk.Workspace, desk.First);
        var dialog = Guid.NewGuid();

        Step(typeof(ScriptDialogAsked), () => Reported(new ScriptDialogOpened(dialog, desk.Shown, Dialog(JavaScriptDialogKind.Alert))));
        Step(typeof(AuthenticationAsked), () => Reported(new AuthenticationChallenged(Guid.NewGuid(), desk.Shown, SignInQuestion())));
        Step(typeof(PermissionAsked), () => Reported(new PermissionRequested(Guid.NewGuid(), desk.Shown,
            new PermissionQuestion(SitePermission.Location, new SiteOrigin("https", "maps.example", 443), new SiteOrigin("https", "maps.example", 443)))));
        Step(typeof(PromptSettled), () => desk.App.Send(new AnswerScriptDialog(dialog, Accepted: true, Text: null)));
        Step(typeof(DownloadDestinationAsked), () => Reported(Destination(Guid.NewGuid(), Transfer(profile, desk.Shown), "notes.txt")));
        Step(typeof(DownloadPreferencesChanged), () => desk.App.Send(new SetSpaceDownloads(new SpaceDownloadPreferences(desk.First,
            AsksWhereToSave: true, Folder: null))));
        Step(typeof(DownloadApprovalAsked), () => Reported(new EngineDownloadChanged(Transfer(profile, desk.Shown,
            EngineDownloadState.AwaitingApproval, warning: EngineDownloadWarning.DangerousFile, token: "danger"))));
        var settings = desk.App.Workspace(desk.Workspace).Current.KnownSpace(desk.First).Settings;
        Step(typeof(SpaceSettingsChanged), () => desk.App.Send(new SetSpaceIdentity(desk.Workspace, desk.First, "Renamed", settings.Symbol,
            settings.Accent)));
        Step(typeof(WindowChanged), () => desk.App.Send(new ShowSpace(desk.Window, desk.Second)));
        desk.App.Send(new ShowSpace(desk.Window, desk.First));
        before = Printed(desk.Queue(desk.Window));

        // A Quick Window's page the window adopts into a tab it does not show leaves the list.
        var quick = Guid.NewGuid();
        desk.App.Send(new OpenPage(quick, desk.Workspace, desk.Second, null, desk.Window));
        desk.App.Report(desk.Engine, new PageCreated(quick));
        desk.App.Report(desk.Engine, new ScriptDialogOpened(Guid.NewGuid(), quick, Dialog(JavaScriptDialogKind.Alert)));
        desk.App.Drain();
        before = Printed(desk.Queue(desk.Window));
        var secondTab = desk.App.Pages.Hosted(desk.Hidden)!.TabId;
        desk.App.Send(new ReleasePage(desk.Hidden, KeepsState: false));
        desk.App.Drain();
        before = Printed(desk.Queue(desk.Window));
        Step(typeof(PageChanged), () => desk.App.Send(new MovePage(quick, desk.Workspace, desk.Second, secondTab, desk.Window)));

        // A locked Space hides its downloads' questions until it unlocks.
        desk.App.Send(new SetSpaceAccess(desk.Workspace, desk.First, SpaceAccessPolicy.DeviceOwnerAuthentication));
        var unlocking = Guid.NewGuid();
        desk.App.Send(new BeginUnlockingSpace(desk.Workspace, desk.First, unlocking));
        before = Printed(desk.Queue(desk.Window));
        Step(typeof(SpaceLockChanged), () => desk.App.Send(new FinishUnlockingSpace(desk.First, unlocking, Authenticated: true)));
        Step(typeof(SpaceLockChanged), () => desk.App.Send(new LockSpace(desk.First)));

        // The review's own changes are proven with an extension host below,
        // and a window closing with a download's question that moves. The
        // Windows-only prepared close is exercised with a hidden question.
        Assert.Equal(names.Where(name => !proven.Contains(name)).Select(name => name.Name).Order(),
            new[] { nameof(ClosePageAsked), nameof(CloseReady), nameof(ExtensionInstallChanged), nameof(InstalledExtensionsChanged),
                nameof(SpacesChanged), nameof(WorkspaceChanged), nameof(WindowClosed) }.Order());

        // Something the query does not name leaves the answer as it was.
        var unchanged = Printed(desk.Queue(desk.Window));
        var unrelated = desk.App.Send(new SetSiteZoom(quick, "https://example.com/", 1.25));
        Assert.Contains(unrelated, change => change is SiteZoomChanged);
        Assert.DoesNotContain(unrelated, change => names.Contains(change.GetType()));
        Assert.Equal(unchanged, Printed(desk.Queue(desk.Window)));
    }

    [Fact]
    public void AnExtensionReviewsQueueChangesWithTheExtensionChangesItNames() {
        var (app, chromium, _, workspace, window, first, _, _, secondProfile, listing) = ReviewHost();
        using var disposal = app;
        var names = typeof(WindowPromptQueue).GetCustomAttribute<RefreshedByAttribute>()!.Changes.ToHashSet();
        var before = Printed(app.Query(new WindowPromptQueue(window)));
        void Step(Type proving, IReadOnlyList<Change> changes) {
            var after = Printed(app.Query(new WindowPromptQueue(window)));
            Assert.Contains(changes, change => change.GetType() == proving);
            Assert.NotEqual(before, after);
            Assert.All(changes.Where(change => change.GetType() != proving), change => Assert.DoesNotContain(change.GetType(), names));
            before = after;
        }
        IReadOnlyList<Change> Reported(EngineEvent report) {
            app.Report(chromium, report);
            return app.Drain();
        }
        var install = Guid.NewGuid();
        Step(typeof(ExtensionInstallChanged), app.Send(new BeginExtensionReview(install, window, first, listing, EngineKind.Chromium, "reader", [])));
        app.Report(chromium, new ExtensionDownloaded(install));
        app.Drain();
        before = Printed(app.Query(new WindowPromptQueue(window)));
        var question = new ExtensionInstallQuestion("reader", "Reader", "2.1", "", [], Icon: null, CanWithholdSiteAccess: false,
            WithholdsSiteAccess: false);
        // The consent arrives with the review moving to Asking, so both names refresh it.
        var asked = Reported(new ExtensionInstallRequested(Guid.NewGuid(), install, question));
        Assert.Contains(asked, change => change is ExtensionInstallAsked);
        Assert.NotEqual(before, Printed(app.Query(new WindowPromptQueue(window))));
        before = Printed(app.Query(new WindowPromptQueue(window)));
        Step(typeof(InstalledExtensionsChanged), Reported(new ExtensionsListed(secondProfile, [Installed("reader")])));
        var added = Guid.NewGuid();
        Step(typeof(SpacesChanged), app.Send(new CreateSpace(workspace, Guid.NewGuid(), added)));
        Step(typeof(WorkspaceChanged), app.Send(new BeginDeletingSpace(workspace, Guid.NewGuid(), added, Guid.NewGuid())));
    }

    #endregion

    #region Reattaching and installs no window reviews

    /// A download's question whose window closes goes to the window its
    /// workspace returns to, or, with none open, to the next one that opens;
    /// it is listed there only while its Space may be seen, and its old
    /// window may no longer answer it.
    [Fact]
    public void ADownloadsQuestionWhoseWindowClosesGoesToTheWindowItsWorkspaceReturnsTo() {
        using var desk = Desk(DevicePlatform.Windows);
        var names = typeof(WindowPromptQueue).GetCustomAttribute<RefreshedByAttribute>()!.Changes.ToHashSet();
        var profile = ProfileOf(desk.App, desk.Workspace, desk.First);
        desk.App.Report(desk.Engine, Destination(Guid.NewGuid(), Transfer(profile, desk.Shown), "notes.txt"));
        desk.App.Drain();
        var prompt = Assert.Single(desk.Waiting(desk.Window));
        Assert.Empty(desk.Waiting(desk.Other));

        // Its window closes with another open: the other lists it, and the
        // closing alone tells the other window's held answer to look again.
        var before = Printed(desk.Queue(desk.Other));
        var closed = desk.App.Send(new CloseWindow(desk.Window));
        Assert.Contains(closed, change => change is WindowClosed);
        Assert.All(closed.Where(change => change is not WindowClosed), change => Assert.DoesNotContain(change.GetType(), names));
        Assert.NotEqual(before, Printed(desk.Queue(desk.Other)));
        Assert.Equal([prompt], desk.Waiting(desk.Other));
        Assert.Equal(new WindowNotOpen(desk.Window), Refusal(desk.App,
            new AnswerWindowPrompt(desk.Window, new AnswerDownloadDestination(prompt, Path: null))));

        // With no window open it waits; the next window over the workspace takes
        // it, but lists it only once its locked Space unlocks.
        desk.App.Send(new CloseWindow(desk.Other));
        desk.App.Send(new SetSpaceAccess(desk.Workspace, desk.First, SpaceAccessPolicy.DeviceOwnerAuthentication));
        var next = Guid.NewGuid();
        desk.App.Send(new OpenWindow(next, desk.Workspace, Saved: false, null, null, [], RestoresTabs: true));
        Assert.Empty(desk.Waiting(next));
        Assert.Equal(new PromptNotInWindow(prompt, next), Refusal(desk.App,
            new AnswerWindowPrompt(next, new AnswerDownloadDestination(prompt, Path: null))));
        var unlocking = Guid.NewGuid();
        desk.App.Send(new BeginUnlockingSpace(desk.Workspace, desk.First, unlocking));
        desk.App.Send(new FinishUnlockingSpace(desk.First, unlocking, Authenticated: true));
        Assert.Equal([prompt], desk.Waiting(next));
        Assert.Contains(new PromptSettled(prompt), desk.App.Send(new AnswerWindowPrompt(next, new AnswerDownloadDestination(prompt, Path: null))));
        Assert.Equal(new SettleDownloadDestination(prompt, Path: null), desk.Binding.Commands[^1]);
    }

    /// An install `InstallExtension` begins, as the Apple apps begin every
    /// install, has no review in the core: its pages going and coming, and
    /// the engine's reports about them, end nothing and publish nothing about
    /// it, and its question waits and is answered as before.
    [Fact]
    public void AnInstallNoWindowReviewsIsLeftAloneByPageReports() {
        var (app, chromium, binding, _, window, first, _, firstProfile, _, listing) = ReviewHost();
        using var disposal = app;
        var install = Guid.NewGuid();
        app.Send(new InstallExtension(install, first, EngineKind.Chromium, "reader", [], PreApproved: false));
        app.Report(chromium, new ExtensionDownloaded(install));
        var asked = Guid.NewGuid();
        app.Report(chromium, new ExtensionInstallRequested(asked, install, new ExtensionInstallQuestion("reader", "Reader", "2.1", "",
            [], Icon: null, CanWithholdSiteAccess: false, WithholdsSiteAccess: false)));
        app.Drain();
        Assert.Empty(app.Query(new WindowPromptQueue(window)).Reviews);
        Assert.Empty(app.Query(new WindowPromptQueue(window)).Waiting);

        var page = Guid.NewGuid();
        app.Send(new OpenPage(page, app.Pages.Hosted(listing)!.WorkspaceId, first, null, window));
        app.Report(chromium, new PageCreated(page));
        app.Report(chromium, new PageClosed(listing, RestoreState: null));
        var reported = app.Drain().Concat(app.Send(new ReleasePage(page, KeepsState: false))).ToList();
        Assert.DoesNotContain(reported, change => change is ExtensionInstallChanged or PromptSettled);
        Assert.DoesNotContain(binding.Commands, command => command is EndExtensionInstall or SettleExtensionInstall);

        app.Send(new AnswerExtensionInstall(asked, Accepted: true, WithholdsSiteAccess: false, []));
        Assert.Equal(new SettleExtensionInstall(asked, Accepted: true, WithholdsSiteAccess: false), binding.Commands[^1]);
        app.Report(chromium, new ExtensionInstalled(install, firstProfile));
        Assert.Equal(new EndExtensionInstall(install), binding.Commands[^1]);
    }

    /// Where the platform refuses stranded page prompts, a page's question
    /// settles once its window closes while the page lives on, or once its
    /// engine's binding retires; on the Mac, iPhone and iPad it settles only as
    /// it always did, when its page goes.
    [Theory]
    [InlineData("windows", true)]
    [InlineData("desktop", false)]
    [InlineData("mobile", false)]
    public void APagesQuestionLeftByItsWindowOrEngineSettlesOnlyWhereThePlatformRefusesIt(string platform, bool refuses) {
        using (var desk = Desk(DevicePlatform.Named(platform))) {
            var prompt = Guid.NewGuid();
            desk.App.Report(desk.Engine, new ScriptDialogOpened(prompt, desk.Quick, Dialog(JavaScriptDialogKind.Alert)));
            desk.App.Drain();
            var closed = desk.App.Send(new CloseWindow(desk.Other));
            var pageLives = desk.App.Pages.Hosted(desk.Quick) is not null;
            Assert.Equal(refuses || !pageLives, closed.Contains(new PromptSettled(prompt)));
            Assert.Equal(!refuses && pageLives, desk.App.Prompts.WaitingPrompts.ContainsKey(prompt));
            Assert.True(desk.Binding.Commands.Count(command => command is SettleScriptDialog settle && settle.PromptId == prompt) <= 1);
        }
        using (var desk = Desk(DevicePlatform.Named(platform))) {
            var prompt = Guid.NewGuid();
            desk.App.Report(desk.Engine, new ScriptDialogOpened(prompt, desk.Shown, Dialog(JavaScriptDialogKind.Confirm)));
            desk.App.Drain();
            desk.App.UnregisterEngine(desk.Engine);
            Assert.Equal(refuses, desk.App.Drain().Contains(new PromptSettled(prompt)));
            Assert.Equal(!refuses, desk.App.Prompts.WaitingPrompts.ContainsKey(prompt));
        }
    }

    /// A review's Cancel stops it only from the window that shows it; its
    /// consent makes only the copies it offered, each once; and a consent its
    /// engine withdrew is forgotten, so nothing later declines it.
    [Fact]
    public void AReviewIsCanceledOnlyFromItsWindowCopiesOnlyWhatItOfferedAndForgetsAWithdrawnConsent() {
        var (app, chromium, binding, workspace, window, first, second, firstProfile, secondProfile, listing) = ReviewHost();
        using var disposal = app;
        var other = Guid.NewGuid();
        app.Send(new OpenWindow(other, workspace, Saved: false, null, null, [], RestoresTabs: true));
        var question = new ExtensionInstallQuestion("reader", "Reader", "2.1", "", [], Icon: null, CanWithholdSiteAccess: false,
            WithholdsSiteAccess: false);

        var canceling = Guid.NewGuid();
        app.Send(new BeginExtensionReview(canceling, window, first, listing, EngineKind.Chromium, "reader", []));
        Assert.Equal(new ExtensionReviewNotInWindow(canceling, other), Refusal(app, new CancelExtensionReview(other, canceling)));
        Assert.Single(app.Query(new WindowPromptQueue(window)).Reviews);
        var stopped = app.Send(new CancelExtensionReview(window, canceling));
        Assert.Equal(ExtensionInstallFailure.Canceled, Assert.Single(stopped.OfType<ExtensionInstallChanged>()).Install.Failure);

        // A consent naming Spaces it did not offer copies only to the offered one, once.
        var copying = Guid.NewGuid();
        app.Send(new BeginExtensionReview(copying, window, first, listing, EngineKind.Chromium, "reader", []));
        app.Report(chromium, new ExtensionDownloaded(copying));
        var asked = Guid.NewGuid();
        app.Report(chromium, new ExtensionInstallRequested(asked, copying, question));
        app.Send(new AnswerWindowPrompt(window, new AnswerExtensionInstall(asked, Accepted: true, WithholdsSiteAccess: false,
            [Guid.NewGuid(), second, first, second])));
        app.Report(chromium, new ExtensionInstalled(copying, firstProfile));
        Assert.Equal(new InstallExtensionPackage(copying, secondProfile), binding.Commands[^1]);
        app.Report(chromium, new ExtensionInstalled(copying, secondProfile));
        Assert.Equal(new EndExtensionInstall(copying), binding.Commands[^1]);
        Assert.Single(binding.Commands.OfType<InstallExtensionPackage>(), command => command.InstallId == copying
            && command.ProfileId == secondProfile);

        // The engine withdraws a consent: the review prepares again, and
        // canceling it declines no withdrawn question.
        var withdrawing = Guid.NewGuid();
        app.Send(new BeginExtensionReview(withdrawing, window, first, listing, EngineKind.Chromium, "notes", []));
        app.Report(chromium, new ExtensionDownloaded(withdrawing));
        var withdrawn = Guid.NewGuid();
        app.Report(chromium, new ExtensionInstallRequested(withdrawn, withdrawing, question with { ExtensionId = "notes" }));
        app.Drain();
        app.Report(chromium, new PromptWithdrawn(withdrawn));
        var review = Assert.Single(app.Query(new WindowPromptQueue(window)).Reviews);
        Assert.Equal(ExtensionInstallStage.Downloading, review.Install.Stage);
        Assert.Empty(app.Query(new WindowPromptQueue(window)).Waiting);
        app.Send(new CancelExtensionReview(window, withdrawing));
        Assert.DoesNotContain(binding.Commands, command => command is SettleExtensionInstall settle && settle.PromptId == withdrawn);
        Assert.Equal(new EndExtensionInstall(withdrawing), binding.Commands[^1]);
    }

    /// What a site supplies loses the characters that reverse or break a
    /// sentence, and is cut with an ellipsis at its bound.
    [Fact]
    public void ASitesRealmCannotReverseOrFloodTheSignInsWords() {
        using var desk = Desk(DevicePlatform.Windows);
        PromptText Realm(string realm) {
            var prompt = Guid.NewGuid();
            desk.App.Report(desk.Engine, new AuthenticationChallenged(prompt, desk.Shown, SignInQuestion() with { Realm = realm }));
            var signIn = Assert.IsType<SignInPrompt>(desk.Queue(desk.Window).Waiting.Single(waiting => waiting.PromptId == prompt).Surface);
            return Assert.IsType<PromptNamedText>(signIn.Display.Paragraphs[0]).Argument;
        }
        Assert.Equal(new PromptLiteralText("Staff fdp.exe"), Realm("Staff\u202E\u2066 fdp.exe\n\u0007"));
        var flooded = Assert.IsType<PromptLiteralText>(Realm(new string('x', 10_000))).Text;
        Assert.Equal(PromptLiteral.Realm.Limit, flooded.Length);
        Assert.EndsWith("…", flooded, StringComparison.Ordinal);
    }

    /// Every field a page, a site or a package supplies loses line and
    /// paragraph separators, and a long origin keeps its end: a script's
    /// message keeps only its line breaks, its field's text keeps none of the
    /// characters that reverse it, a permission's sites are bounded, and a
    /// consent's version is cleaned like its other words.
    [Fact]
    public void WhatASiteOrPackageSuppliesIsCleanedInEveryFieldAPromptShows() {
        using var desk = Desk(DevicePlatform.Windows);
        PromptSurface Surface(Guid prompt) => desk.Queue(desk.Window).Waiting.Single(waiting => waiting.PromptId == prompt).Surface;

        var realm = Guid.NewGuid();
        desk.App.Report(desk.Engine, new AuthenticationChallenged(realm, desk.Shown, SignInQuestion() with { Realm = "Staff\u2028Admin\u2029" }));
        Assert.Equal(new PromptLiteralText("StaffAdmin"),
            Assert.IsType<PromptNamedText>(Assert.IsType<SignInPrompt>(Surface(realm)).Display.Paragraphs[0]).Argument);

        var text = Guid.NewGuid();
        desk.App.Report(desk.Engine, new ScriptDialogOpened(text, desk.Shown,
            Dialog(JavaScriptDialogKind.Prompt, message: "One\u2028two\nthree", defaultText: "abc\u202Edef\u2029")));
        var field = Assert.IsType<ScriptTextPrompt>(Surface(text));
        Assert.Equal(new PromptLiteralText("Onetwo\nthree"), Assert.Single(field.Display.Paragraphs));
        Assert.Equal("abcdef", field.DefaultText);

        var asked = Guid.NewGuid();
        var host = new string('a', 900) + ".bank.example";
        desk.App.Report(desk.Engine, new PermissionRequested(asked, desk.Shown, new PermissionQuestion(SitePermission.Camera,
            new SiteOrigin("https", host + "\u202E", 8443), new SiteOrigin("https", "top.example", 443))));
        var request = Assert.IsType<AnchoredPermissionPrompt>(Surface(asked));
        var frame = Assert.IsType<PromptPairText>(Assert.Single(request.Display.Paragraphs));
        var site = Assert.IsType<PromptLiteralText>(frame.First).Text;
        Assert.Equal($"https://{host}:8443", site);
        Assert.All(request.Display.Actions, action =>
            Assert.Equal(site, Assert.IsType<PromptLiteralText>(Assert.IsType<PromptPairText>(action.AccessibilityTitle).First).Text));
    }

    /// A Space that could take a copy only after the consent was offered is
    /// neither shown with it nor copied to, even when the answer names it.
    [Fact]
    public void AConsentCopiesOnlyToTheSpacesItOfferedWhenItWasAsked() {
        var (app, chromium, binding, workspace, window, first, second, firstProfile, secondProfile, listing) = ReviewHost();
        using var disposal = app;
        var install = Guid.NewGuid();
        app.Send(new BeginExtensionReview(install, window, first, listing, EngineKind.Chromium, "reader", []));
        app.Report(chromium, new ExtensionDownloaded(install));
        var asked = Guid.NewGuid();
        app.Report(chromium, new ExtensionInstallRequested(asked, install, new ExtensionInstallQuestion("reader", "Reader", "2.1", "", [],
            Icon: null, CanWithholdSiteAccess: false, WithholdsSiteAccess: false)));
        app.Drain();

        // A third Space becomes able to take a copy after the offer was drawn.
        var third = Guid.NewGuid();
        app.Send(new CreateSpace(workspace, Guid.NewGuid(), third));
        var thirdProfile = app.Workspace(workspace).Current.KnownSpace(third).ProfileId;
        app.Report(chromium, new ExtensionsListed(thirdProfile, []));
        Assert.Contains(third, app.Query(new ExtensionCopyDestinations(first, EngineKind.Chromium, "reader")).SpaceIds);
        var consent = Assert.IsType<ExtensionConsentPrompt>(Assert.Single(app.Query(new WindowPromptQueue(window)).Waiting).Surface);
        Assert.Equal([second], consent.Copies.SpaceIds);

        app.Send(new AnswerWindowPrompt(window, new AnswerExtensionInstall(asked, Accepted: true, WithholdsSiteAccess: false, [third, second])));
        app.Report(chromium, new ExtensionInstalled(install, firstProfile));
        Assert.Equal(new InstallExtensionPackage(install, secondProfile), binding.Commands[^1]);
        app.Report(chromium, new ExtensionInstalled(install, secondProfile));
        Assert.Equal(new EndExtensionInstall(install), binding.Commands[^1]);
        Assert.DoesNotContain(binding.Commands, command => command is InstallExtensionPackage package && package.ProfileId == thirdProfile);
    }

    /// A destination must be a full path to a file on this device, the form
    /// every platform sends: anything else is refused before the question
    /// settles, so it keeps waiting and the engine hears nothing, and a full
    /// path as this device spells one (on a Mac, a file URL's POSIX path)
    /// settles it and names the download's file, whether the answer comes
    /// bare, as the Apple apps send it, or from its window. `path` is null
    /// for that full path, which each machine running the tests spells its
    /// own way.
    [Theory]
    [InlineData("https://files.example/setup.pkg", false)]
    [InlineData("file:///tmp/setup.pkg", false)]
    [InlineData("setup.pkg", false)]
    [InlineData("../Downloads/setup.pkg", false)]
    [InlineData(null, false)]
    [InlineData(null, true)]
    public void ADestinationIsAcceptedOnlyAsAFullPathToAFileHere(string? path, bool bare) {
        using var desk = Desk();
        var profile = ProfileOf(desk.App, desk.Workspace, desk.First);
        desk.App.Report(desk.Engine, Destination(Guid.NewGuid(), Transfer(profile, desk.Shown), "setup.pkg"));
        desk.App.Drain();
        var prompt = Assert.Single(desk.Waiting(desk.Window));
        var commands = desk.Binding.Commands.Count;
        var accepted = path is null;
        path ??= HostFile("setup.pkg");
        Intent answer = bare ? new AnswerDownloadDestination(prompt, path)
            : new AnswerWindowPrompt(desk.Window, new AnswerDownloadDestination(prompt, path));
        if (!accepted) {
            Assert.Equal(new InvalidDownloadDestination(prompt), Refusal(desk.App, answer));
            Assert.Equal(commands, desk.Binding.Commands.Count);
            Assert.Equal([prompt], desk.Waiting(desk.Window));
            return;
        }
        var changes = desk.App.Send(answer);
        Assert.Contains(new PromptSettled(prompt), changes);
        Assert.Equal(new SettleDownloadDestination(prompt, path), desk.Binding.Commands[^1]);
        Assert.Equal(new Uri(path).AbsoluteUri, changes.OfType<DownloadUpdated>().Last().Download.Destination);
    }

    /// A Windows chooser must name a file or explicitly cancel. A refused
    /// destination leaves the question and its engine waiting.
    [Theory]
    [InlineData("")]
    [InlineData("/")]
    [InlineData("/tmp/")]
    [InlineData(@"/tmp\")]
    [InlineData(@"C:\")]
    [InlineData("C:/")]
    [InlineData(@"C:\Downloads\")]
    [InlineData("C:/Downloads/")]
    [InlineData(@"C:\Downloads/")]
    [InlineData(@"C:/Downloads\")]
    public void AWindowsDownloadDestinationMustHaveAFilename(string path) {
        using var desk = Desk(DevicePlatform.Windows);
        var profile = ProfileOf(desk.App, desk.Workspace, desk.First);
        var prompt = Guid.NewGuid();
        desk.App.Report(desk.Engine, Destination(prompt, Transfer(profile, desk.Shown), "notes.txt"));
        desk.App.Drain();
        var commands = desk.Binding.Commands.Count;

        Assert.Equal(new InvalidDownloadDestination(prompt), Refusal(desk.App,
            new AnswerWindowPrompt(desk.Window, new AnswerDownloadDestination(prompt, path))));
        Assert.Equal([prompt], desk.Waiting(desk.Window));
        Assert.Equal(commands, desk.Binding.Commands.Count);
    }

    /// A Windows chooser can answer after its window changes Spaces. Its
    /// question is hidden there and still belongs to that window.
    [Fact]
    public void AWindowsDownloadChooserCanAnswerAcrossSpacesOnlyInItsWindow() {
        using var desk = Desk(DevicePlatform.Windows);
        var profile = ProfileOf(desk.App, desk.Workspace, desk.First);
        var prompt = Guid.NewGuid();
        desk.App.Report(desk.Engine, Destination(prompt, Transfer(profile, desk.Shown), "notes.txt"));
        desk.App.Drain();
        Assert.Equal([prompt], desk.Waiting(desk.Window));
        desk.App.Send(new ShowSpace(desk.Window, desk.Second));
        Assert.Empty(desk.Waiting(desk.Window));
        Assert.Empty(desk.Waiting(desk.Other));

        var path = Path.Combine(Path.GetTempPath(), "notes.txt");
        var answer = new AnswerDownloadDestination(prompt, path);
        var commands = desk.Binding.Commands.Count;
        Assert.Equal(new PromptNotInWindow(prompt, desk.Other),
            Refusal(desk.App, new AnswerWindowPrompt(desk.Other, answer)));
        Assert.Equal(commands, desk.Binding.Commands.Count);
        Assert.Contains(new PromptSettled(prompt), desk.App.Send(new AnswerWindowPrompt(desk.Window, answer)));
        Assert.Equal(new SettleDownloadDestination(prompt, path), desk.Binding.Commands[^1]);
        desk.App.Send(new ShowSpace(desk.Window, desk.First));
        Assert.Empty(desk.Waiting(desk.Window));
        Assert.Equal(new UnknownPrompt(prompt), Refusal(desk.App, new AnswerWindowPrompt(desk.Window, answer)));
    }

    /// A Windows download with a waiting question can be canceled only from
    /// its window. On Apple platforms the other window may still cancel it.
    [Theory]
    [InlineData("windows", true)]
    [InlineData("desktop", false)]
    [InlineData("mobile", false)]
    public void OnlyTheOwningWindowMayCancelAPromptedWindowsDownload(string platform, bool requiresOwner) {
        using var desk = Desk(DevicePlatform.Named(platform));
        var profile = ProfileOf(desk.App, desk.Workspace, desk.First);
        var prompt = Guid.NewGuid();
        desk.App.Report(desk.Engine, Destination(prompt, Transfer(profile, desk.Shown), "notes.txt"));
        var download = desk.App.Drain().OfType<DownloadDestinationAsked>().Single().DownloadId;
        var choice = new DownloadMenuChoice(desk.Workspace, desk.First, download, DownloadRowAction.Cancel);
        var otherCancel = new ChooseMenuEntry(choice, new CommandContext(desk.Other, null, InterfaceLayoutDirection.LeftToRight));
        var cancel = otherCancel;
        if (requiresOwner) {
            var commands = desk.Binding.Commands.Count;
            Assert.Equal(new PromptNotInWindow(prompt, desk.Other), Refusal(desk.App, otherCancel));
            Assert.Equal(new PromptAnswerNeedsWindow(prompt), Refusal(desk.App, new CancelDownload(download, "Canceled.")));
            Assert.Equal(commands, desk.Binding.Commands.Count);
            Assert.Equal([prompt], desk.Waiting(desk.Window));
            cancel = new ChooseMenuEntry(choice, new CommandContext(desk.Window, null, InterfaceLayoutDirection.LeftToRight));
        }

        var changes = desk.App.Send(cancel);
        Assert.Contains(new PromptSettled(prompt), changes);
        Assert.Equal(DownloadPhase.Canceled, changes.OfType<DownloadUpdated>().Single().Download.Phase);
        Assert.Equal(new CancelEngineDownload(profile, "7"), desk.Binding.Commands[^1]);
        Assert.Equal(new UnknownPrompt(prompt), Refusal(desk.App,
            new AnswerWindowPrompt(desk.Window, new AnswerDownloadDestination(prompt, Path: null))));
    }

    [Fact]
    public void AConsentsVersionIsCleanedAndBoundedLikeItsOtherWords() {
        var (app, chromium, _, _, window, first, _, _, _, listing) = ReviewHost();
        using var disposal = app;
        var install = Guid.NewGuid();
        app.Send(new BeginExtensionReview(install, window, first, listing, EngineKind.Chromium, "reader", []));
        app.Report(chromium, new ExtensionDownloaded(install));
        app.Report(chromium, new ExtensionInstallRequested(Guid.NewGuid(), install, new ExtensionInstallQuestion("reader",
            "Reader\u2028", "2.1\u202E" + new string('9', 200), "", [], Icon: null, CanWithholdSiteAccess: true, WithholdsSiteAccess: true)));
        var consent = Assert.IsType<ExtensionConsentPrompt>(Assert.Single(app.Query(new WindowPromptQueue(window)).Waiting).Surface);
        var version = Assert.IsType<PromptLiteralText>(consent.Version).Text;
        Assert.Equal(PromptLiteral.ExtensionVersion.Limit, version.Length);
        Assert.StartsWith("2.19", version, StringComparison.Ordinal);
        Assert.Equal(new PromptLiteralText("Reader"), consent.Display.Title);
        Assert.True(consent.Withholds);
    }

    #endregion

    #region Bare answers

    /// On Windows a question is answered only from the window that shows it:
    /// every answer, cancel and install that reaches the core bare is refused,
    /// changes nothing and reaches no engine, and the same answer inside
    /// `AnswerWindowPrompt` from the owning window settles it. On the Mac,
    /// iPhone and iPad the bare answers settle as they always have.
    [Theory]
    [InlineData("windows", true)]
    [InlineData("desktop", false)]
    [InlineData("mobile", false)]
    public void ABareAnswerIsRefusedOnlyWhereTheWindowAnswers(string platform, bool refuses) {
        using var desk = Desk(DevicePlatform.Named(platform));
        var profile = ProfileOf(desk.App, desk.Workspace, desk.First);
        var origin = new SiteOrigin("https", "maps.example", 443);
        var (dialog, signIn, permission) = (Guid.NewGuid(), Guid.NewGuid(), Guid.NewGuid());
        desk.App.Report(desk.Engine, new ScriptDialogOpened(dialog, desk.Shown, Dialog(JavaScriptDialogKind.Confirm)));
        desk.App.Report(desk.Engine, new AuthenticationChallenged(signIn, desk.Shown, SignInQuestion()));
        desk.App.Report(desk.Engine, new PermissionRequested(permission, desk.Shown,
            new PermissionQuestion(SitePermission.Location, origin, origin)));
        desk.App.Report(desk.Engine, Destination(Guid.NewGuid(), Transfer(profile, desk.Shown), "notes.txt"));
        desk.App.Report(desk.Engine, new EngineDownloadChanged(Transfer(profile, desk.Shown, EngineDownloadState.AwaitingApproval,
            warning: EngineDownloadWarning.DangerousFile, token: "danger") with { DownloadId = "8" }));
        desk.App.Drain();
        var waiting = desk.Waiting(desk.Window);
        var destination = desk.App.EngineDownloads.WaitingPrompts.Single(entry => entry.Value.Question == EngineDownloadQuestion.Destination).Key;
        var approval = desk.App.EngineDownloads.WaitingPrompts.Single(entry => entry.Value.Question == EngineDownloadQuestion.Approval).Key;
        PromptIntent[] answers = [
            new AnswerScriptDialog(dialog, Accepted: true, Text: null),
            new AnswerAuthentication(signIn, Credential: null),
            new AnswerPermission(permission, Grants: false, Remembers: false),
            new AnswerDownloadDestination(destination, HostFile("notes.txt")),
            new AnswerDownloadApproval(approval, Approved: false)
        ];
        Assert.Equal(answers.Select(answer => answer.PromptId).Order(), waiting.Order());
        foreach (var answer in answers) {
            var commands = desk.Binding.Commands.Count;
            if (refuses) {
                Assert.Equal(new PromptAnswerNeedsWindow(answer.PromptId), Refusal(desk.App, answer));
                Assert.Equal(commands, desk.Binding.Commands.Count);
                Assert.Contains(answer.PromptId, desk.Waiting(desk.Window));
                Assert.Contains(new PromptSettled(answer.PromptId), desk.App.Send(new AnswerWindowPrompt(desk.Window, answer)));
            } else {
                Assert.Contains(new PromptSettled(answer.PromptId), desk.App.Send(answer));
            }
            Assert.True(desk.Binding.Commands.Count > commands);
            Assert.DoesNotContain(answer.PromptId, desk.Waiting(desk.Window));
        }
    }

    /// On Windows an install starts only through a review a window shows,
    /// and its consent is answered and its review canceled only from there;
    /// elsewhere `InstallExtension`, its bare answer and its cancel work as
    /// they always have.
    [Theory]
    [InlineData("windows", true)]
    [InlineData("desktop", false)]
    [InlineData("mobile", false)]
    public void ABareInstallItsAnswerAndItsCancelAreRefusedOnlyWhereTheWindowAnswers(string platform, bool refuses) {
        var session = TwoSpaceSession();
        using var app = new OhmApp(new AppConfiguration(null, DevicePlatform.Named(platform)!));
        var binding = new RecordingEngine();
        var chromium = app.RegisterEngine(new EngineRegistration(EngineKind.Chromium,
            [.. EngineCapability.Required, EngineCapability.Extensions], IsDefault: true), binding.Run);
        var workspace = TestWorkspaces.Open(app, session);
        var (first, firstProfile) = (SpaceId(session["spaces"]![0]!), ProfileId(session["spaces"]![0]!));
        var window = Guid.NewGuid();
        app.Send(new OpenWindow(window, workspace, Saved: false, null, null, [], RestoresTabs: true));
        app.Send(new ShowSpace(window, first));
        app.Report(chromium, new ExtensionsListed(firstProfile, []));
        app.Drain();
        var question = new ExtensionInstallQuestion("reader", "Reader", "2.1", "", [], Icon: null, CanWithholdSiteAccess: false,
            WithholdsSiteAccess: false);

        var bare = Guid.NewGuid();
        var commands = binding.Commands.Count;
        if (refuses) {
            Assert.Equal(new ExtensionInstallNeedsReview(bare), Refusal(app,
                new InstallExtension(bare, first, EngineKind.Chromium, "reader", [], PreApproved: false)));
            Assert.Equal(commands, binding.Commands.Count);
        } else {
            app.Send(new InstallExtension(bare, first, EngineKind.Chromium, "reader", [], PreApproved: false));
            Assert.Equal(new DownloadExtension(bare, firstProfile, "reader"), binding.Commands[^1]);
            app.Send(new CancelExtensionInstall(bare));
            Assert.Equal(new EndExtensionInstall(bare), binding.Commands[^1]);
        }

        var reviewed = Guid.NewGuid();
        app.Send(new BeginExtensionReview(reviewed, window, first, null, EngineKind.Chromium, "reader", []));
        app.Report(chromium, new ExtensionDownloaded(reviewed));
        var asked = Guid.NewGuid();
        app.Report(chromium, new ExtensionInstallRequested(asked, reviewed, question));
        app.Drain();
        var answer = new AnswerExtensionInstall(asked, Accepted: true, WithholdsSiteAccess: false, []);
        if (refuses) {
            commands = binding.Commands.Count;
            Assert.Equal(new PromptAnswerNeedsWindow(asked), Refusal(app, answer));
            Assert.Equal(new ExtensionInstallNeedsReview(reviewed), Refusal(app, new CancelExtensionInstall(reviewed)));
            Assert.Equal(commands, binding.Commands.Count);
            Assert.Single(app.Query(new WindowPromptQueue(window)).Waiting);
            app.Send(new AnswerWindowPrompt(window, answer));
        } else {
            app.Send(answer);
        }
        Assert.Equal(new SettleExtensionInstall(asked, Accepted: true, WithholdsSiteAccess: false), binding.Commands[^1]);
        Assert.Empty(app.Query(new WindowPromptQueue(window)).Waiting);
    }

    /// Only Windows offers the window an explicit denial when Site Controls are dismissed.
    [Theory]
    [InlineData("windows", true)]
    [InlineData("desktop", false)]
    [InlineData("mobile", false)]
    public void DismissingSiteControlsSettlesOneDenialWithoutRemembering(string platform, bool offersDismissal) {
        using var desk = Desk(DevicePlatform.Named(platform));
        var id = Guid.NewGuid();
        var origin = new SiteOrigin("https", "example.com", 443);
        desk.App.Report(desk.Engine, new PermissionRequested(id, desk.Shown, new PermissionQuestion(SitePermission.Camera, origin, origin)));
        var surface = Assert.IsType<AnchoredPermissionPrompt>(Assert.Single(desk.Queue(desk.Window).Waiting).Surface);
        Assert.All(surface.Display.Actions, action => Assert.False(action.IsDefault || action.AnswersEscape));
        if (!offersDismissal) {
            Assert.Null(surface.Dismissal);
            desk.App.Send(new AnswerPermission(id, Grants: true, Remembers: false));
            Assert.Equal(new SettlePermission(id, Grants: true, Remembers: false), desk.Binding.Commands[^1]);
            return;
        }
        var dismissal = Assert.IsType<AnswerWindowPrompt>(Assert.IsType<PromptCommitMove>(surface.Dismissal).Intent);
        Assert.Equal(new PromptNotInWindow(id, desk.Other), Refusal(desk.App, dismissal with { WindowId = desk.Other }));
        desk.App.Send(dismissal);
        Assert.Equal(new UnknownPrompt(id), Refusal(desk.App, dismissal));
        Assert.Equal(new SettlePermission(id, Grants: false, Remembers: false),
            Assert.Single(desk.Binding.Commands.OfType<SettlePermission>()));
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public void ABlockSavedWhilePermissionWaitsDoesNotMakeDismissalRemembered(bool remembers) {
        using var desk = Desk(DevicePlatform.Windows);
        var id = Guid.NewGuid();
        var origin = new SiteOrigin("https", "example.com", 443);
        desk.App.Report(desk.Engine, new PermissionRequested(id, desk.Shown, new PermissionQuestion(SitePermission.Camera, origin, origin)));
        var surface = Assert.IsType<AnchoredPermissionPrompt>(Assert.Single(desk.Queue(desk.Window).Waiting).Surface);
        desk.App.Send(new DecideSitePermission(desk.First, origin, SitePermission.Camera, Detail: null, SitePermissionDecision.DenyPersistently));
        var answer = remembers
            ? new AnswerWindowPrompt(desk.Window, new AnswerPermission(id, Grants: false, Remembers: true))
            : Assert.IsType<AnswerWindowPrompt>(Assert.IsType<PromptCommitMove>(surface.Dismissal).Intent);
        Assert.Empty(desk.App.Send(answer).OfType<SitePermissionsChanged>());
        Assert.Equal(new SettlePermission(id, Grants: false, Remembers: remembers),
            Assert.Single(desk.Binding.Commands.OfType<SettlePermission>()));
        Assert.Equal(SitePermissionDecision.DenyPersistently, desk.App.Query(new SiteDecision(desk.First, origin, SitePermission.Camera, null)).Decision);
    }

    [Fact]
    public void ExternalApplicationConsentBelongsToItsWindowSpaceOriginAndScheme() {
        using var desk = Desk(DevicePlatform.Windows);
        var origin = new SiteOrigin("https", "example.com", 443);
        var request = new ExternalApplicationHandoff(desk.Window, desk.Shown, desk.First, origin, "mailto:test@example.com?subject=Sample",
            Choice: null);

        var pending = desk.App.Query(request);
        Assert.NotNull(pending.Prompt);
        Assert.False(pending.Opens);
        Assert.Null(desk.App.Query(request with { Choice = ExternalApplicationChoice.Cancel }).Remember);
        Assert.False(desk.App.Query(request with { Choice = ExternalApplicationChoice.Cancel }).Opens);
        var once = desk.App.Query(request with { Choice = ExternalApplicationChoice.Open });
        Assert.True(once.Opens);
        Assert.Null(once.Remember);
        Assert.NotNull(desk.App.Query(request).Prompt);
        Assert.False(desk.App.Query(request with { WindowId = desk.Other, Choice = ExternalApplicationChoice.Open }).Opens);
        Assert.False(desk.App.Query(request with { Destination = "file:///private", Choice = ExternalApplicationChoice.Open }).Opens);

        var remembered = desk.App.Query(request with { Choice = ExternalApplicationChoice.AlwaysAllow });
        Assert.True(remembered.Opens);
        desk.App.Send(Assert.IsType<DecideSitePermission>(remembered.Remember));
        Assert.True(desk.App.Query(request).Opens);
        Assert.NotNull(desk.App.Query(request with { Destination = "maps:somewhere" }).Prompt);
        Assert.NotNull(desk.App.Query(request with { Origin = new SiteOrigin("https", "other.example", 443) }).Prompt);
        desk.App.Send(new ShowSpace(desk.Window, desk.Second));
        Assert.NotNull(desk.App.Query(request with { PageId = desk.Hidden, SpaceId = desk.Second }).Prompt);

        desk.App.Send(new DecideSitePermission(desk.Second, origin, SitePermission.ExternalApplications, "mailto",
            SitePermissionDecision.DenyPersistently));
        var blocked = desk.App.Query(request with { PageId = desk.Hidden, SpaceId = desk.Second, Choice = ExternalApplicationChoice.AlwaysAllow });
        Assert.False(blocked.Opens);
        Assert.Null(blocked.Remember);
    }

    /// A Settings review belongs to its Windows window through consent and acknowledgement across Spaces.
    [Theory]
    [InlineData("windows", true)]
    [InlineData("desktop", false)]
    [InlineData("mobile", false)]
    public void ASettingsReviewStaysWithItsWindowAcrossSpacesAndAfterItsInstallEnds(string platform, bool keepsReview) {
        var (app, engine, binding, workspace, window, first, second, firstProfile, secondProfile, _) =
            ReviewHost(DevicePlatform.Named(platform));
        using var disposal = app;
        var other = Guid.NewGuid();
        app.Send(new OpenWindow(other, workspace, Saved: false, null, null, [], RestoresTabs: true));
        app.Send(new ShowSpace(window, second));
        var install = Guid.NewGuid();
        app.Send(new BeginExtensionReview(install, window, first, null, EngineKind.Chromium, "reader", []));
        Assert.Empty(app.Query(new WindowPromptQueue(other)).Reviews);
        if (!keepsReview) {
            Assert.Empty(app.Query(new WindowPromptQueue(window)).Reviews);
            app.Send(new ShowSpace(window, first));
        }
        Assert.Single(app.Query(new WindowPromptQueue(window)).Reviews);
        app.Report(engine, new ExtensionDownloaded(install));
        var prompt = Guid.NewGuid();
        app.Report(engine, new ExtensionInstallRequested(prompt, install,
            new ExtensionInstallQuestion("reader", "Reader", "1", "", [], Icon: null, CanWithholdSiteAccess: false, WithholdsSiteAccess: false)));
        Assert.Single(app.Query(new WindowPromptQueue(window)).Waiting);
        var answer = new AnswerExtensionInstall(prompt, Accepted: true, WithholdsSiteAccess: false, [second]);
        if (keepsReview) app.Send(new AnswerWindowPrompt(window, answer));
        else app.Send(answer);
        app.Report(engine, new ExtensionInstalled(install, firstProfile));
        app.Report(engine, new ExtensionInstalled(install, secondProfile));
        Assert.Equal(new EndExtensionInstall(install), binding.Commands[^1]);
        if (!keepsReview) {
            Assert.Empty(app.Query(new WindowPromptQueue(window)).Reviews);
            return;
        }
        var ended = Assert.Single(app.Query(new WindowPromptQueue(window)).Reviews);
        Assert.Equal(2, ended.Install.InstalledCount);
        var button = Assert.Single(ended.Display.Actions);
        Assert.True(button.IsDefault && button.AnswersEscape);
        var acknowledge = Assert.IsType<CancelExtensionReview>(Assert.IsType<PromptCommitMove>(button.Move).Intent);
        var commands = binding.Commands.Count;
        Assert.Equal(new ExtensionReviewNotInWindow(install, other), Refusal(app, acknowledge with { WindowId = other }));
        Assert.Single(app.Send(acknowledge).OfType<PromptSettled>());
        Assert.Empty(app.Send(acknowledge));
        Assert.Empty(app.Query(new WindowPromptQueue(window)).Reviews);
        Assert.Equal(commands, binding.Commands.Count);
    }

    [Fact]
    public void WaitingExtensionConsentPrecedesOlderResultsInTheWindowQueue() {
        var (app, engine, _, _, window, first, _, profile, _, _) = ReviewHost(DevicePlatform.Windows);
        using var disposal = app;
        var older = Guid.NewGuid();
        var newer = Guid.NewGuid();
        var waiting = Guid.NewGuid();
        app.Send(new BeginExtensionReview(older, window, first, null, EngineKind.Chromium, "reader", []));
        app.Report(engine, new ExtensionInstallFailed(older, profile, ExtensionInstallFailure.DownloadFailed));
        app.Send(new BeginExtensionReview(newer, window, first, null, EngineKind.Chromium, "notes", []));
        app.Report(engine, new ExtensionInstallFailed(newer, profile, ExtensionInstallFailure.DownloadFailed));
        app.Send(new BeginExtensionReview(waiting, window, first, null, EngineKind.Chromium, "tools", []));
        app.Report(engine, new ExtensionDownloaded(waiting));
        var prompt = Guid.NewGuid();
        app.Report(engine, new ExtensionInstallRequested(prompt, waiting,
            new ExtensionInstallQuestion("tools", "Tools", "1", "", [], Icon: null, CanWithholdSiteAccess: false, WithholdsSiteAccess: false)));

        Assert.Equal([waiting, older, newer], app.Query(new WindowPromptQueue(window)).Reviews.Select(review => review.Install.InstallId));
        app.Send(new AnswerWindowPrompt(window, new AnswerExtensionInstall(prompt, Accepted: false, WithholdsSiteAccess: false, [])));
        Assert.Equal([older, newer], app.Query(new WindowPromptQueue(window)).Reviews.Take(2).Select(review => review.Install.InstallId));
    }

    [Fact]
    public void AnEndedReviewHidesWhileItsSpaceIsLockedAndIsReleasedWhenItIsDeleted() {
        var (app, engine, _, workspace, window, first, second, _, profile, _) = ReviewHost(DevicePlatform.Windows);
        using var disposal = app;
        var install = Guid.NewGuid();
        var acknowledge = new CancelExtensionReview(window, install);
        var queue = new WindowPromptQueue(window);
        app.Send(new ShowSpace(window, first));
        app.Send(new BeginExtensionReview(install, window, second, null, EngineKind.Chromium, "reader", []));
        app.Report(engine, new ExtensionInstallFailed(install, profile, ExtensionInstallFailure.DownloadFailed));
        Assert.Equal(install, Assert.Single(app.Query(queue).Reviews).Install.InstallId);

        app.Send(new SetSpaceAccess(workspace, second, SpaceAccessPolicy.DeviceOwnerAuthentication));
        Assert.Empty(app.Query(queue).Reviews);
        Assert.Equal(new ExtensionReviewNotInWindow(install, window), Refusal(app, acknowledge));
        var unlock = Guid.NewGuid();
        app.Send(new BeginUnlockingSpace(workspace, second, unlock));
        app.Send(new FinishUnlockingSpace(second, unlock, Authenticated: true));
        Assert.Equal(install, Assert.Single(app.Query(queue).Reviews).Install.InstallId);

        app.Send(new BeginDeletingSpace(workspace, window, second, Guid.NewGuid()));
        Assert.Empty(app.Query(queue).Reviews);
        Assert.Empty(app.Send(acknowledge));
    }

    /// Closing the owner discards both its finished review and its still-unconsented install.
    [Fact]
    public void ClosingTheReviewWindowDiscardsItsResultAndStopsAnUnconsentedInstall() {
        var (app, engine, binding, workspace, window, first, second, firstProfile, _, _) = ReviewHost(DevicePlatform.Windows);
        using var disposal = app;
        app.Send(new ShowSpace(window, second));
        var ended = Guid.NewGuid();
        var waiting = Guid.NewGuid();
        app.Send(new BeginExtensionReview(ended, window, first, null, EngineKind.Chromium, "reader", []));
        app.Report(engine, new ExtensionInstallFailed(ended, firstProfile, ExtensionInstallFailure.DownloadFailed));
        Assert.True(Assert.Single(app.Query(new WindowPromptQueue(window)).Reviews).Display.Warns);
        app.Send(new BeginExtensionReview(waiting, window, first, null, EngineKind.Chromium, "notes", []));
        app.Send(new CloseWindow(window));
        Assert.Single(binding.Commands.OfType<EndExtensionInstall>(), command => command.InstallId == waiting);
        app.Send(new OpenWindow(window, workspace, Saved: false, null, null, [], RestoresTabs: true));
        Assert.Empty(app.Query(new WindowPromptQueue(window)).Reviews);
    }

    /// A consent's copy destinations keep their identity and clean their labels before crossing the wire.
    [Fact]
    public void ConsentDescribesCopyDestinationsWithoutDirectionControls() {
        var (app, engine, _, _, window, first, second, _, _, _) = ReviewHost(DevicePlatform.Windows, "Re\u202Esearch");
        using var disposal = app;
        var install = Guid.NewGuid();
        app.Send(new BeginExtensionReview(install, window, first, null, EngineKind.Chromium, "reader", []));
        app.Report(engine, new ExtensionDownloaded(install));
        app.Report(engine, new ExtensionInstallRequested(Guid.NewGuid(), install,
            new ExtensionInstallQuestion("reader", "Reader", "1", "", [], Icon: null, CanWithholdSiteAccess: false, WithholdsSiteAccess: false)));
        var surface = Assert.IsType<ExtensionConsentPrompt>(Assert.Single(app.Query(new WindowPromptQueue(window)).Waiting).Surface);
        Assert.Equal(new ExtensionConsentDestination(second, new PromptLiteralText("Research")), Assert.Single(Assert.IsAssignableFrom<IReadOnlyList<ExtensionConsentDestination>>(surface.Destinations)));
    }

    #endregion
}

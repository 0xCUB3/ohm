using OhmKernel.Application;
using OhmKernel.Contracts;

using Xunit;

namespace OhmKernel.Tests;

/// One list of extensions for each profile, whichever engines run it: an
/// engine that was not running catches up when it next is, nothing here starts
/// one, and no extension is lost on the way.
public sealed partial class BrowserContractsTests {
    #region Types

    /// An engine that keeps extensions for one profile, does what the core
    /// asks of it, and says what it then keeps.
    private sealed class ExtensionKeeper(EngineKind kind, Guid profile) {
        public Dictionary<string, InstalledExtension> Kept { get; } = [];
        public List<EngineCommand> Commands { get; } = [];
        public HashSet<string> Refuses { get; } = [];
        private readonly Queue<EngineEvent> answers = [];
        private readonly Dictionary<Guid, string> installs = [];
        private readonly Dictionary<Guid, Guid> prompts = [];

        public void Run(EngineCommand command) {
            Commands.Add(command);
            switch (command) {
                case ListEngineExtensions list when list.ProfileId == profile: List(); break;
                case ChangeEngineExtension { Change: ExtensionChange.Remove } change: Kept.Remove(change.ExtensionId); List(); break;
                case ChangeEngineExtension change:
                    var changed = Kept[change.ExtensionId];
                    Kept[change.ExtensionId] = change.Change switch {
                        ExtensionChange.Enable => changed with { Enabled = true },
                        ExtensionChange.Disable => changed with { Enabled = false },
                        ExtensionChange.Pin => changed with { Pinned = true },
                        _ => changed with { Pinned = false }
                    };
                    List();
                    break;
                case SetEngineExtensionSites sites: Kept[sites.ExtensionId] = Kept[sites.ExtensionId] with { SiteAccess = sites.Access }; List(); break;
                case DownloadExtension download:
                    installs[download.InstallId] = download.ExtensionId;
                    answers.Enqueue(new ExtensionDownloaded(download.InstallId,
                        kind == EngineKind.WebKit ? $"/packages/{download.ExtensionId}.crx" : null));
                    break;
                case InstallExtensionPackage install:
                    var prompt = Guid.NewGuid();
                    prompts[prompt] = install.InstallId;
                    answers.Enqueue(new ExtensionInstallRequested(prompt, install.InstallId, new ExtensionInstallQuestion(installs[install.InstallId],
                        installs[install.InstallId], "1.0", "", [], Icon: null, CanWithholdSiteAccess: true, WithholdsSiteAccess: false)));
                    break;
                case SettleExtensionInstall settle:
                    var id = installs[prompts[settle.PromptId]];
                    if (Refuses.Contains(id)) {
                        answers.Enqueue(new ExtensionInstallFailed(prompts[settle.PromptId], profile, ExtensionInstallFailure.Refused));
                        break;
                    }
                    Kept[id] = Installed(id) with { SiteAccess = new(settle.WithholdsSiteAccess, []), Pinned = kind == EngineKind.WebKit };
                    answers.Enqueue(new ExtensionInstalled(prompts[settle.PromptId], profile));
                    List();
                    break;
            }
        }

        public void List() => answers.Enqueue(new ExtensionsListed(profile, [.. Kept.Values]));

        public bool Answer(OhmApp app, Engine engine) {
            if (!answers.TryDequeue(out var answer)) return false;
            app.Report(engine, answer);
            return true;
        }
    }

    /// The Mac with both engines, WebKit in the app and Chromium started only
    /// by a page, over one Space.
    private sealed class TwoEngineHost : IDisposable {
        public OhmApp App { get; }
        public ExtensionKeeper WebKit { get; }
        public ExtensionKeeper Chromium { get; }
        public Guid Space { get; }
        public Guid Profile { get; }
        public TestClock Clock { get; } = new(DateTimeOffset.UnixEpoch.AddYears(56));
        private readonly Engine webKit;
        private readonly Engine chromium;
        private readonly Guid workspace, tab, window = Guid.NewGuid();
        private Guid page;

        public TwoEngineHost(string? directory = null, ExtensionKeeper? keptWebKit = null, ExtensionKeeper? keptChromium = null,
            System.Text.Json.Nodes.JsonNode? session = null) {
            App = new(new AppConfiguration(directory, DevicePlatform.Desktop), Clock, new TestIds());
            session ??= SavedSession().Document["session"]!;
            (Space, tab, Profile) = (SpaceId(session["spaces"]![0]!), TabId(session["spaces"]![0]!, 0), ProfileId(session["spaces"]![0]!));
            WebKit = keptWebKit ?? new(EngineKind.WebKit, Profile);
            Chromium = keptChromium ?? new(EngineKind.Chromium, Profile);
            EngineCapability[] capabilities = [.. EngineCapability.Required, EngineCapability.Extensions];
            webKit = App.RegisterEngine(new EngineRegistration(EngineKind.WebKit, capabilities, IsDefault: true), WebKit.Run);
            chromium = App.RegisterEngine(new EngineRegistration(EngineKind.Chromium, capabilities, IsDefault: false), Chromium.Run);
            if (directory is not null && App.StoredSync is null) App.Send(Initialization(session.AsObject()));
            workspace = directory is null ? TestWorkspaces.Open(App, session) : TestWorkspaces.OpenStored(App).Workspace;
            App.Send(new OpenWindow(window, workspace, Saved: false, null, null, [], RestoresTabs: true));
        }

        /// The profile's list as the core last published it.
        public IReadOnlyList<InstalledExtension> Listed { get; private set; } = [];

        public InstalledExtension? Extension(string id) => Listed.FirstOrDefault(extension => extension.Id == id);

        /// Both engines answer until neither has anything left to say.
        public void Settle() {
            for (int turn = 0; WebKit.Answer(App, webKit) || Chromium.Answer(App, chromium); turn++) Assert.True(turn < 200);
            Follow(App.Drain());
        }

        private void Follow(IReadOnlyList<Change> changes) =>
            Listed = changes.OfType<InstalledExtensionsChanged>().LastOrDefault()?.Extensions ?? Listed;

        public void Send(Intent intent) {
            Follow(App.Send(intent));
            Settle();
        }

        public void Install(string id) => Send(new InstallExtension(Guid.NewGuid(), Space, id, [], PreApproved: true));

        /// A page opens on Chromium, which starts it.
        public void StartChromium() {
            App.Send(new SelectDefaultEngine(EngineKind.Chromium));
            page = Guid.NewGuid();
            App.Send(new OpenPage(page, workspace, Space, tab, window));
            // Until it made the page it may not run, and would answer from its disk.
            Assert.IsNotType<ListEngineExtensions>(Chromium.Commands.LastOrDefault(command => command is CreatePage or ListEngineExtensions));
            App.Report(chromium, new PageCreated(page));
            Settle();
        }

        /// Whether the core takes the page at `url` an extension opened in Chromium by itself.
        public bool Takes(string url) {
            var offer = Guid.NewGuid();
            App.Report(chromium, new PageOffered(offer, Profile, SourcePageId: null, window, SpaceId: null, url, Foreground: true));
            return !Chromium.Commands.Contains(new RejectOfferedPage(offer));
        }

        /// Chromium's last page goes.
        public void StopChromium() => Send(new ReleasePage(page, KeepsState: false));

        public void Dispose() => App.Dispose();
    }

    #endregion

    [Fact]
    public void AnExtensionAddedOnceReachesTheOtherEngineWhenAPageStartsIt() {
        using var host = new TwoEngineHost();
        host.Send(new ListExtensions(host.Space));
        host.Install("reader");
        host.Send(new SetExtensionSites(host.Space, "reader", new(OnlyOnSites: true, ["Example.com", "example.com"])));
        // Chromium was asked what it kept from before, and nothing since.
        Assert.Equal([new ListEngineExtensions(host.Profile)], host.Chromium.Commands);

        host.StartChromium();
        Assert.Contains(host.Chromium.Commands, command => command is DownloadExtension { ExtensionId: "reader", Package: "/packages/reader.crx" });
        var access = new ExtensionSiteAccess(OnlyOnSites: true, ["example.com"]);
        Assert.Equal((true, access), (host.Chromium.Kept["reader"].Enabled, host.Chromium.Kept["reader"].SiteAccess));
        Assert.Equal((true, true, access), (host.Extension("reader")!.Enabled, host.Extension("reader")!.Pinned, host.WebKit.Kept["reader"].SiteAccess));

        // From here both follow each change at once.
        host.Send(new ChangeExtension(host.Space, "reader", ExtensionChange.Disable));
        Assert.False(host.WebKit.Kept["reader"].Enabled || host.Chromium.Kept["reader"].Enabled);
    }

    [Fact]
    public void AnExtensionThePersonAlreadyHadOpensNoFirstRunPageInTheOtherEngine() {
        using var host = new TwoEngineHost();
        host.Install("reader");
        host.StartChromium();
        Assert.False(host.Takes("chrome-extension://reader/welcome.html"));
        Assert.False(host.Takes("https://reader.example/welcome"));

        // Nor when Chromium lost its copy and is given it again.
        host.StopChromium();
        host.Chromium.Kept.Remove("reader");
        host.Clock.Now += TimeSpan.FromMinutes(1);
        host.StartChromium();
        Assert.False(host.Takes("chrome-extension://reader/welcome.html"));

        // Another extension's own page opens meanwhile, and so does any once the copy settled.
        Assert.True(host.Takes("chrome-extension://notes/options.html"));
        host.Clock.Now += TimeSpan.FromMinutes(1);
        Assert.True(host.Takes("chrome-extension://reader/options.html"));
        Assert.True(host.Takes("https://reader.example/"));
    }

    [Fact]
    public void AnExtensionAddedWhileBothEnginesRunOpensItsFirstRunPageOnce() {
        using var host = new TwoEngineHost();
        host.StartChromium();
        host.Install("reader");
        Assert.True(host.Takes("https://reader.example/welcome"));
        Assert.False(host.Takes("chrome-extension://reader/welcome.html"));
        // One the other engine's copy already opened stays the only one.
        host.Install("notes");
        Assert.False(host.Takes("https://reader.example/start"));
    }

    [Fact]
    public void WhatChangedWhileAnEngineWasNotRunningHoldsOnceItIs() {
        using var host = new TwoEngineHost();
        host.Install("reader");
        host.Install("notes");
        host.StartChromium();
        host.StopChromium();
        var issued = host.Chromium.Commands.Count;
        host.Send(new ChangeExtension(host.Space, "reader", ExtensionChange.Remove));
        host.Send(new ChangeExtension(host.Space, "notes", ExtensionChange.Disable));
        Assert.Equal(issued, host.Chromium.Commands.Count);

        host.StartChromium();
        Assert.Equal(["notes"], host.Listed.Select(extension => extension.Id));
        Assert.Equal(["notes"], host.Chromium.Kept.Keys);
        Assert.False(host.Chromium.Kept["notes"].Enabled);
    }

    [Fact]
    public void ExtensionsEachEngineKeptBeforeTheListAllStay() {
        using var host = new TwoEngineHost();
        host.WebKit.Kept["both"] = Installed("both") with { Pinned = true };
        host.WebKit.Kept["ours"] = Installed("ours");
        host.Chromium.Kept["both"] = Installed("both") with { SiteAccess = new(OnlyOnSites: true, ["example.com"]) };
        host.Chromium.Kept["theirs"] = Installed("theirs") with { Pinned = true };
        host.Chromium.Kept["off"] = Installed("off") with { Enabled = false };

        host.Send(new ListExtensions(host.Space));
        Assert.Equal(["both", "ours", "theirs", "off"], host.Listed.Select(extension => extension.Id));
        // WebKit takes the one it lacks, and leaves the one that is off until it is on.
        Assert.Equal(["both", "ours", "theirs"], host.WebKit.Kept.Keys);
        // Neither engine is given more than the person allowed in either.
        Assert.Equal(new ExtensionSiteAccess(OnlyOnSites: true, ["example.com"]), host.WebKit.Kept["both"].SiteAccess);

        host.StartChromium();
        Assert.Equal(["both", "off", "ours", "theirs"], host.Chromium.Kept.Keys.Order());
        host.Send(new ChangeExtension(host.Space, "off", ExtensionChange.Enable));
        Assert.True(host.WebKit.Kept["off"].Enabled && host.Chromium.Kept["off"].Enabled);
    }

    [Fact]
    public void ACopyAnEngineLostComesBackAndOneRemovedOnItsOwnPageGoesEverywhere() {
        using var host = new TwoEngineHost();
        host.Install("reader");
        host.Install("notes");
        host.StartChromium();
        host.StopChromium();
        host.Chromium.Kept.Remove("reader");
        host.StartChromium();
        Assert.Equal(["notes", "reader"], host.Chromium.Kept.Keys.Order());

        host.Chromium.Kept.Remove("notes");
        host.Chromium.List();
        host.Settle();
        Assert.Equal(["reader"], host.WebKit.Kept.Keys);
        Assert.Equal(["reader"], host.Listed.Select(extension => extension.Id));

        host.Chromium.Kept["reader"] = host.Chromium.Kept["reader"] with { Enabled = false };
        host.Chromium.List();
        host.Settle();
        Assert.False(host.Extension("reader")!.Enabled || host.WebKit.Kept["reader"].Enabled);
    }

    [Fact]
    public void AnOlderAnswerNeverUndoesANewerChoice() {
        using var host = new TwoEngineHost();
        host.Install("reader");
        host.StartChromium();
        // The answers to each press arrive after the last one.
        foreach (var change in new[] { ExtensionChange.Disable, ExtensionChange.Enable, ExtensionChange.Disable, ExtensionChange.Enable })
            host.App.Send(new ChangeExtension(host.Space, "reader", change));
        host.Settle();
        Assert.True(host.Extension("reader")!.Enabled && host.WebKit.Kept["reader"].Enabled && host.Chromium.Kept["reader"].Enabled);
    }

    [Fact]
    public void AnExtensionOneEngineCannotRunIsKeptForTheOther() {
        using var host = new TwoEngineHost();
        host.WebKit.Refuses.Add("tricky");
        host.Send(new ListExtensions(host.Space));
        host.Install("tricky");
        Assert.Equal([EngineKind.WebKit], host.Extension("tricky")!.UnavailableEngines);
        host.StartChromium();
        Assert.True(host.Chromium.Kept["tricky"].Enabled);
        // WebKit is not asked again for a version it refused.
        host.Send(new ListExtensions(host.Space));
        Assert.Single(host.WebKit.Commands.OfType<DownloadExtension>());
    }

    [Fact]
    public void TheListOutlivesALaunchAndStillKnowsWhatAnEngineOwes() {
        using var directory = new StorageDirectory();
        var session = SavedSession().Document["session"]!;
        ExtensionKeeper webKit, chromium;
        using (var host = new TwoEngineHost(directory.Path, session: session)) {
            (webKit, chromium) = (host.WebKit, host.Chromium);
            host.Install("reader");
            host.Install("notes");
            host.StartChromium();
            host.StopChromium();
            host.Send(new SetExtensionSites(host.Space, "notes", new(OnlyOnSites: true, ["*.example.com"])));
            host.Send(new ChangeExtension(host.Space, "reader", ExtensionChange.Remove));
        }
        using var relaunched = new TwoEngineHost(directory.Path, webKit, chromium, session);
        int issued = chromium.Commands.Count;
        relaunched.Send(new ListExtensions(relaunched.Space));
        Assert.Equal(["notes"], relaunched.Listed.Select(extension => extension.Id));
        Assert.Equal(issued, chromium.Commands.Count);
        relaunched.StartChromium();
        Assert.Equal(["notes"], chromium.Kept.Keys);
        Assert.Equal(new ExtensionSiteAccess(OnlyOnSites: true, ["*.example.com"]), chromium.Kept["notes"].SiteAccess);
    }
}

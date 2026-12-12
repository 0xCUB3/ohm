using System.Text.Json.Nodes;

using OhmKernel.Application;
using OhmKernel.Contracts;

using Xunit;

namespace OhmKernel.Tests;

/// The authorization and ownership contracts of the menus the core answers
/// and the choices `ChooseMenuEntry` runs: a locked Space or a private
/// workspace is never offered what it may not do and ignores it when sent; a
/// row the core marks enabled runs, and one it dims changes nothing or says
/// why; only the rows that announce a refusal do; a row acting on a sidebar
/// selection asks the window to select exactly what it leaves; a download's
/// menu does what the row's own controls do; and a row a platform capability
/// gates is absent where the platform lacks it.
public sealed partial class BrowserContractsTests {
    #region Types

    /// A device showing a Space with open, pinned and saved tabs, a split, a
    /// folder and a group of the open tabs, a saved folder, a loaded page, a
    /// saved site permission, downloads preparing, blocked and finished, a
    /// second Space and a manual setup, in one window.
    private sealed class MenuFixture : IDisposable {
        public required TestDevice Device { get; init; }
        public required Guid Window { get; init; }
        public required Guid Space { get; init; }
        public required Guid OtherSpace { get; init; }
        public required Guid Profile { get; init; }
        public required Guid Shown { get; init; }
        public required Guid Second { get; init; }
        public required Guid Third { get; init; }
        public required Guid Filed { get; init; }
        public required Guid Grouped { get; init; }
        public required Guid Pinned { get; init; }
        public required Guid Saved { get; init; }
        public required Guid Folder { get; init; }
        public required Guid Group { get; init; }
        public required Guid SavedFolder { get; init; }
        public required Guid Split { get; init; }
        public required Guid Page { get; init; }
        public required Guid PermissionRecord { get; init; }
        public required Guid SetupSpace { get; init; }
        public required Guid Preparing { get; init; }
        public required Guid Blocked { get; init; }
        public required Guid Finished { get; init; }

        public Guid Workspace => Device.Workspace;

        public static SiteOrigin Origin { get; } = new("https", "example.com", 443);

        /// The fixture on `platform`, the Mac unless named.
        public static MenuFixture Build(DevicePlatform? platform = null, RecordingEngine? binding = null) {
            var session = TwoSpaceSession();
            var device = new TestDevice(session, platform: platform);
            if (binding is not null) device.Register(binding, EngineCapability.BeforeUnload, EngineCapability.ContentBlocking);
            var space = SpaceId(session["spaces"]![0]!);
            var saved = TabId(session["spaces"]![0]!, 0);
            var window = device.Open(space, (space, saved));
            Guid Open(TabPlacement placement, bool shows, string address) {
                var tabId = Guid.NewGuid();
                device.Send(new OpenTab(device.Workspace, window, space, tabId, new TabContent(address, null, address), placement,
                    AfterTabId: null, Shows: shows, PlacesAsNewTab: false, SavesInSavedFolder: false));
                return tabId;
            }
            var shown = Open(TabPlacement.Current, shows: true, "https://shown.example/");
            var second = Open(TabPlacement.Current, shows: false, "https://second.example/");
            var third = Open(TabPlacement.Current, shows: false, "https://third.example/");
            var filed = Open(TabPlacement.Current, shows: false, "https://filed.example/");
            var grouped = Open(TabPlacement.Current, shows: false, "https://grouped.example/");
            var pinned = Open(TabPlacement.Pinned, shows: false, "https://pinned.example/");
            device.Send(new JoinSplit(device.Workspace, window, space, third, second, Index: null));
            var folder = Guid.NewGuid();
            var group = Guid.NewGuid();
            device.Send(new CreateFolder(device.Workspace, space, folder, TabPlacement.Current, ParentId: null, "Work", Color: null,
                Symbol: null, [filed], LeavesSplits: false));
            device.Send(new CreateFolder(device.Workspace, space, group, TabPlacement.Current, ParentId: null, "Reading", Color: null,
                Symbol: null, [grouped], LeavesSplits: false, IsGroup: true));
            var page = device.ShowPage(window, space, shown, PageSnapshot.Blank with { Url = "https://shown.example/", Title = "Shown" });
            var decided = device.Send(new DecideSitePermission(space, Origin, SitePermission.Camera, Detail: null,
                SitePermissionDecision.DenyPersistently));
            device.Send(new StartSetup(device.Workspace, SetupEntry.ManualSetup));
            var added = device.Send(new AddSetupSpace());
            var current = device.Authority.Current.Space(space)!;
            Guid Download(string name) {
                var downloadId = Guid.NewGuid();
                device.Send(new BeginDownload(downloadId, current.ProfileId, name, DateTimeOffset.UnixEpoch, IsAcknowledged: false));
                return downloadId;
            }
            var preparing = Download("preparing.pdf");
            var blocked = Download("blocked.pdf");
            device.Send(new BlockAutomaticDownload(blocked));
            var finished = Download("finished.pdf");
            device.Send(new SetDownloadDestination(finished, Path.Combine(Path.GetTempPath(), "finished.pdf"), "finished.pdf"));
            device.Send(new FinishDownload(finished, FinalByteCount: 1024));
            return new() {
                Device = device,
                Window = window,
                Space = space,
                OtherSpace = SpaceId(session["spaces"]![1]!),
                Profile = current.ProfileId,
                Shown = shown,
                Second = second,
                Third = third,
                Filed = filed,
                Grouped = grouped,
                Pinned = pinned,
                Saved = saved,
                Folder = folder,
                Group = group,
                SavedFolder = current.Folders.Single(candidate => candidate.Location == TabPlacement.Saved).Id,
                Split = current.Tabs.Single(tab => tab.Id == second).SplitGroupId!.Value,
                Page = page,
                PermissionRecord = decided.OfType<SitePermissionsChanged>().First().Records.Single().Id,
                SetupSpace = added.OfType<SetupDraftChanged>().Last().Draft!.Spaces.Single(candidate => candidate.IsNew).SpaceId,
                Preparing = preparing,
                Blocked = blocked,
                Finished = finished
            };
        }

        /// The window's context, naming `revision` as its selection's.
        public CommandContext Context(int? revision = null) =>
            new(Window, PageId: null, InterfaceLayoutDirection.LeftToRight, PageFacts: null, revision);

        public MenuAnswer Answer(Query<MenuAnswer> question) => Device.Query(question);

        public IReadOnlyList<Change> Choose(MenuChoice choice, int? revision = null) =>
            Device.Send(new ChooseMenuEntry(choice, Context(revision)));

        public void Dispose() => Device.Dispose();
    }

    #endregion

    #region Static Variables

    /// The fixture's tabs, each named for a menu's test.
    private static IReadOnlyList<(string Name, Func<MenuFixture, Guid> Tab)> MenuTabs { get; } = [
        ("shown", fixture => fixture.Shown), ("second", fixture => fixture.Second), ("third", fixture => fixture.Third),
        ("filed", fixture => fixture.Filed), ("grouped", fixture => fixture.Grouped), ("pinned", fixture => fixture.Pinned),
        ("saved", fixture => fixture.Saved)
    ];

    /// Every menu the core answers, asked of the fixture.
    private static IReadOnlyList<(string Name, Func<MenuFixture, Query<MenuAnswer>> Question)> MenuQuestions { get; } = [
        .. MenuTabs.Select(tab => ($"tab {tab.Name}", (Func<MenuFixture, Query<MenuAnswer>>)(fixture => new TabContextMenu(
            fixture.Workspace, fixture.Window, fixture.Space, tab.Tab(fixture), InterfaceLayoutDirection.LeftToRight, IsShared: true)))),
        ("folder", fixture => new FolderContextMenu(fixture.Workspace, fixture.Window, fixture.Space, fixture.Folder)),
        ("group", fixture => new FolderContextMenu(fixture.Workspace, fixture.Window, fixture.Space, fixture.Group)),
        ("saved folder", fixture => new FolderContextMenu(fixture.Workspace, fixture.Window, fixture.Space, fixture.SavedFolder)),
        ("selected split", fixture => new SelectionContextMenu(fixture.Workspace, fixture.Window, fixture.Space,
            [fixture.Second, fixture.Third], [])),
        ("selected tabs", fixture => new SelectionContextMenu(fixture.Workspace, fixture.Window, fixture.Space,
            [fixture.Shown, fixture.Pinned, fixture.Saved], [])),
        ("selected folder", fixture => new SelectionContextMenu(fixture.Workspace, fixture.Window, fixture.Space, [fixture.Shown],
            [fixture.Folder])),
        ("split", fixture => new SplitGroupContextMenu(fixture.Workspace, fixture.Window, fixture.Space, fixture.Split)),
        ("header", fixture => new SpaceHeaderMenu(fixture.Workspace, fixture.Window, fixture.Space)),
        ("background", fixture => new SidebarBackgroundMenu(fixture.Workspace, fixture.Window, fixture.Space)),
        ("settings", fixture => new SpaceSettingsMenu(fixture.Workspace, fixture.Window, fixture.Space)),
        ("settings other", fixture => new SpaceSettingsMenu(fixture.Workspace, fixture.Window, fixture.OtherSpace)),
        ("page", fixture => new SpacePageMenu(fixture.Workspace, fixture.Window, fixture.Space)),
        ("ohm", fixture => new SpaceGroupOhmMenu(fixture.Workspace, fixture.Window, fixture.Space)),
        ("picker ohm", fixture => new SpacePickerOhmMenu(fixture.Workspace, fixture.Window, fixture.Space)),
        ("shortcut", _ => new ShortcutRowMenu(ShortcutCommand.ToggleSelectedTabPinned)),
        ("reserved shortcut", _ => new ShortcutRowMenu(ShortcutCommand.NewTab)),
        ("site permission", fixture => new SitePermissionMenu(fixture.Space, MenuFixture.Origin, SitePermission.Popups)),
        ("permission record", fixture => new SitePermissionRecordMenu(fixture.Space, fixture.PermissionRecord)),
        ("website data", fixture => new WebsiteDataMenu(fixture.Profile, Ephemeral: false, "example.com")),
        ("setup space", fixture => new SetupSpaceMenu(fixture.Workspace, fixture.SetupSpace)),
        ("peek", fixture => new PeekDestinationMenu(fixture.Workspace)),
        ("locked space", fixture => new LockedSpaceMenu(fixture.Workspace, fixture.Window, fixture.Space)),
        ("back", fixture => new NavigationHistoryMenu(fixture.Window, fixture.Page, HistoryMenuDirection.Back)),
        ("forward", fixture => new NavigationHistoryMenu(fixture.Window, fixture.Page, HistoryMenuDirection.Forward)),
        ("extension", fixture => new ExtensionActionMenu(fixture.Window, fixture.Space, EngineKind.Chromium, "reader")),
        ("menu bar", fixture => new MainMenuBar(fixture.Window, fixture.Page)),
        ("preparing download", fixture => new DownloadRowMenu(fixture.Workspace, fixture.Window, fixture.Space, fixture.Preparing)),
        ("blocked download", fixture => new DownloadRowMenu(fixture.Workspace, fixture.Window, fixture.Space, fixture.Blocked)),
        ("finished download", fixture => new DownloadRowMenu(fixture.Workspace, fixture.Window, fixture.Space, fixture.Finished)),
        ("finished file", fixture => new DownloadFileMenu(fixture.Workspace, fixture.Window, fixture.Space, fixture.Finished)),
        .. UtilitySurface.All.Select(surface => ($"{surface.Name} filters", (Func<MenuFixture, Query<MenuAnswer>>)(fixture =>
            new UtilityFilterMenu(fixture.Workspace, fixture.Window, fixture.Space, surface, surface.Filters[^1])))),
        ("common lists", fixture => new UtilitySurfaceMenu(fixture.Workspace, fixture.Window, fixture.Space, UtilitySurface.History))
    ];

    #endregion

    #region Actions - Tests

    /// Every row of every menu the core marks enabled runs in the state it
    /// was answered for without a refusal, and every row it dims changes
    /// nothing when chosen anyway, or only says why the core refuses it.
    [Fact]
    public void SidebarDismissalKeepsSavedTabsUntilAnUnloadedTabIsExplicitlyDeleted() {
        using var fixture = MenuFixture.Build(DevicePlatform.Windows);
        var device = fixture.Device;
        var workspace = fixture.Workspace;
        var space = fixture.Space;
        var window = fixture.Window;
        var query = new SidebarTabControls(workspace, window, space, []);
        SidebarTabControl? Control(Guid tabId) => device.Query(query).SingleOrDefault(control => control.TabId == tabId);
        SidebarTabActionChoice Choice(Guid tabId, SidebarTabAction action, bool middleClick = false) =>
            new(workspace, space, tabId, action, middleClick, IsNativeResident: false);

        Assert.Null(Control(fixture.Saved));
        var page = device.ShowPage(window, space, fixture.Saved, PageSnapshot.Blank with { Url = "https://saved.example/" });
        var pinnedPage = device.ShowPage(window, space, fixture.Pinned, PageSnapshot.Blank with { Url = "https://pinned.example/" });
        Assert.Same(SidebarTabAction.Unload, Control(fixture.Saved)?.Button);
        Assert.Null(Control(fixture.Pinned)?.Button);
        Assert.Same(SidebarTabAction.Unload, Control(fixture.Pinned)?.MiddleClick);
        Assert.Same(SidebarTabAction.Close, Control(fixture.Second)?.Button);

        device.Send(new SetAppPreferences(workspace, AppPreferences.Default with { UnloadedSavedTabsStay = false }));
        Assert.Empty(fixture.Choose(Choice(fixture.Saved, SidebarTabAction.Delete)));
        Assert.Contains(new PageRemoved(page), fixture.Choose(Choice(fixture.Saved, SidebarTabAction.Unload)));
        Assert.Contains(device.Authority.Current.Space(space)!.Tabs, tab => tab.Id == fixture.Saved);
        Assert.Same(SidebarTabAction.Delete, Control(fixture.Saved)?.Button);
        Assert.Empty(fixture.Choose(Choice(fixture.Saved, SidebarTabAction.Delete, middleClick: true)));
        fixture.Choose(Choice(fixture.Saved, SidebarTabAction.Delete));
        Assert.DoesNotContain(device.Authority.Current.Space(space)!.Tabs, tab => tab.Id == fixture.Saved);

        Assert.Contains(new PageRemoved(pinnedPage), fixture.Choose(Choice(fixture.Pinned, SidebarTabAction.Unload, middleClick: true)));
        Assert.Contains(device.Authority.Current.Space(space)!.Tabs, tab => tab.Id == fixture.Pinned);
        Assert.Null(Control(fixture.Pinned));
        fixture.Choose(Choice(fixture.Second, SidebarTabAction.Close));
        Assert.DoesNotContain(device.Authority.Current.Space(space)!.Tabs, tab => tab.Id == fixture.Second);
        Assert.Contains(device.Authority.Current.Space(space)!.Tabs, tab => tab.Id == fixture.Third);
    }

    [Fact]
    public void WindowsLockChoiceAsksToVerifyBeforeProtectingTheSpace() {
        using var windows = MenuFixture.Build(DevicePlatform.Windows);
        var choice = new SpaceMenuChoice(windows.Workspace, windows.Space, SpaceMenuAction.TurnLockOn);
        var requested = Assert.IsType<PlatformActionRequested>(Assert.Single(windows.Choose(choice)));
        var verify = Assert.IsType<VerifySpaceProtection>(requested.Action);

        Assert.Equal(windows.Window, requested.WindowId);
        Assert.Equal(windows.Space, verify.SpaceId);
        Assert.Equal(windows.Profile, verify.ProfileId);
        Assert.False(windows.Device.Authority.Current.Space(windows.Space)!.Settings.RequiresAuthentication);
        Assert.Equal(new SetSpaceAccess(windows.Workspace, windows.Space, SpaceAccessPolicy.DeviceOwnerAuthentication),
            verify.Intent);

        using var mac = MenuFixture.Build();
        mac.Choose(new SpaceMenuChoice(mac.Workspace, mac.Space, SpaceMenuAction.TurnLockOn));
        Assert.True(mac.Device.Authority.Current.Space(mac.Space)!.Settings.RequiresAuthentication);
    }

    [Fact]
    public void EveryEnabledMenuRowRunsWithoutARefusalAndEveryDimmedRowChangesNothing() {
        foreach (var (name, question) in MenuQuestions) {
            var fixture = MenuFixture.Build();
            try {
                var rows = Choosable(fixture.Answer(question(fixture)).Rows);
                Assert.True(rows.Count > 0, $"{name} answers rows to choose");
                for (int index = 0; index < rows.Count; index++) {
                    var (choice, isEnabled) = Choosable(fixture.Answer(question(fixture)).Rows)[index];
                    var changes = fixture.Choose(choice);
                    if (isEnabled) {
                        Assert.False(changes.Any(Announces), $"{name} row {index} ({choice}) is refused");
                    } else {
                        Assert.True(changes.All(Announces), $"{name} row {index} ({choice}) changes something while dimmed");
                    }
                    // A row that changed what the core holds is answered again in a state of its own.
                    if (changes.Any(change => change is not PlatformActionRequested)) {
                        fixture.Dispose();
                        fixture = MenuFixture.Build();
                    }
                }
            } finally {
                fixture.Dispose();
            }
        }
    }

    /// A locked Space's sidebar and utility list menus answer nothing, its
    /// Settings rows leave out what needs it unlocked, and every choice it was
    /// offered unlocked changes nothing once it locks. A private workspace is
    /// offered no lock, no Sub-Space, no group to join, no extension change
    /// and nothing of another profile's downloads, and ignores each when sent
    /// anyway.
    [Fact]
    public void ALockedSpaceOrPrivateWorkspaceIsOfferedNothingItMayNotChooseAndIgnoresItWhenSent() {
        using var fixture = MenuFixture.Build();
        IReadOnlyList<Query<MenuAnswer>> sidebar = [
            new TabContextMenu(fixture.Workspace, fixture.Window, fixture.Space, fixture.Second, InterfaceLayoutDirection.LeftToRight),
            new FolderContextMenu(fixture.Workspace, fixture.Window, fixture.Space, fixture.Folder),
            new SelectionContextMenu(fixture.Workspace, fixture.Window, fixture.Space, [fixture.Shown, fixture.Filed], []),
            new SplitGroupContextMenu(fixture.Workspace, fixture.Window, fixture.Space, fixture.Split),
            new SpaceHeaderMenu(fixture.Workspace, fixture.Window, fixture.Space),
            new SidebarBackgroundMenu(fixture.Workspace, fixture.Window, fixture.Space),
            new ExtensionActionMenu(fixture.Window, fixture.Space, EngineKind.Chromium, "reader"),
            new DownloadRowMenu(fixture.Workspace, fixture.Window, fixture.Space, fixture.Blocked),
            new DownloadRowMenu(fixture.Workspace, fixture.Window, fixture.Space, fixture.Finished),
            new DownloadFileMenu(fixture.Workspace, fixture.Window, fixture.Space, fixture.Finished),
            new UtilityFilterMenu(fixture.Workspace, fixture.Window, fixture.Space, UtilitySurface.History, UtilityFilter.Everything),
            new UtilitySurfaceMenu(fixture.Workspace, fixture.Window, fixture.Space, UtilitySurface.Archive)
        ];
        // A command's row runs as the command does, by the command's own rules, so
        // only the menus' own rows are the Space's to refuse.
        var unlockedChoices = sidebar.SelectMany(question => Choosable(fixture.Answer(question).Rows)).Select(row => row.Choice)
            .Where(choice => choice is not MenuCommandChoice)
            .Concat(Choosable(fixture.Answer(new SpaceSettingsMenu(fixture.Workspace, fixture.Window, fixture.Space)).Rows)
                .Select(row => row.Choice).OfType<SpaceMenuChoice>()
                .Where(choice => choice.Action == SpaceMenuAction.Rename || choice.Action == SpaceMenuAction.EditOhm))
            .ToList();
        Assert.NotEmpty(unlockedChoices);

        fixture.Device.Send(new SetSpaceAccess(fixture.Workspace, fixture.Space, SpaceAccessPolicy.DeviceOwnerAuthentication));
        Assert.All(sidebar, question => Assert.Empty(fixture.Answer(question).Rows));
        var lockedSettings = Actions<SpaceMenuChoice, SpaceMenuAction>(
            fixture.Answer(new SpacePageMenu(fixture.Workspace, fixture.Window, fixture.Space)), choice => choice.Action);
        Assert.DoesNotContain(SpaceMenuAction.Rename, lockedSettings);
        Assert.DoesNotContain(SpaceMenuAction.EditOhm, lockedSettings);
        Assert.DoesNotContain(SpaceMenuAction.ResetAppearance, lockedSettings);
        Assert.Contains(SpaceMenuAction.TurnLockOff, lockedSettings);
        foreach (var choice in unlockedChoices) Assert.Empty(fixture.Choose(choice));

        var privateSession = SavedSession().Document["session"]!;
        var privateWorkspace = fixture.Device.Attach(privateSession, WorkspaceKind.Private);
        var privateSpace = fixture.Device.Session(privateWorkspace).Current.Spaces[0].Id;
        var privateWindow = fixture.Device.OpenIn(privateWorkspace, privateSpace);
        var privateRows = fixture.Answer(new SpaceSettingsMenu(privateWorkspace, privateWindow, privateSpace)).Rows
            .Concat(fixture.Answer(new SidebarBackgroundMenu(privateWorkspace, privateWindow, privateSpace)).Rows).ToList();
        var privateActions = Actions<SpaceMenuChoice, SpaceMenuAction>(new MenuAnswer(privateRows), choice => choice.Action);
        Assert.DoesNotContain(SpaceMenuAction.TurnLockOn, privateActions);
        Assert.DoesNotContain(SpaceMenuAction.NewSubSpace, privateActions);
        Assert.DoesNotContain(SpaceMenuAction.NewSubSpaceHere, privateActions);
        Assert.Empty(Choosable(privateRows).Select(row => row.Choice).OfType<JoinSpaceGroupChoice>());
        var privateExtension = Actions<ExtensionMenuChoice, ExtensionMenuAction>(
            fixture.Answer(new ExtensionActionMenu(privateWindow, privateSpace, EngineKind.Chromium, "reader")), choice => choice.Action);
        Assert.DoesNotContain(ExtensionMenuAction.PinToToolbar, privateExtension);
        Assert.DoesNotContain(ExtensionMenuAction.RemoveExtension, privateExtension);
        Assert.Empty(fixture.Answer(new DownloadRowMenu(privateWorkspace, privateWindow, privateSpace, fixture.Finished)).Rows);
        Assert.Empty(fixture.Answer(new DownloadFileMenu(privateWorkspace, privateWindow, privateSpace, fixture.Finished)).Rows);
        var context = new CommandContext(privateWindow, PageId: null, InterfaceLayoutDirection.LeftToRight);
        IReadOnlyList<MenuChoice> forbidden = [
            new SpaceMenuChoice(privateWorkspace, privateSpace, SpaceMenuAction.TurnLockOn),
            new SpaceMenuChoice(privateWorkspace, privateSpace, SpaceMenuAction.NewSubSpace),
            new SpaceMenuChoice(privateWorkspace, privateSpace, SpaceMenuAction.NewSubSpaceHere),
            new JoinSpaceGroupChoice(privateWorkspace, privateSpace, privateSpace),
            new ExtensionMenuChoice(privateSpace, EngineKind.Chromium, "reader", ExtensionMenuAction.PinToToolbar),
            new DownloadMenuChoice(privateWorkspace, privateSpace, fixture.Blocked, DownloadRowAction.Remove),
            new DownloadDestinationChoice(privateWorkspace, privateSpace, fixture.Finished, DownloadDestination.Open)
        ];
        foreach (var choice in forbidden) Assert.Empty(fixture.Device.Send(new ChooseMenuEntry(choice, context)));
    }

    /// Choosing a list from a Space's Common Lists menu asks the window to make
    /// it the list that Space's button opens, naming the Space, since each
    /// Space keeps its own and the window may show another by the time it acts.
    [Fact]
    public void ChoosingACommonListNamesTheSpaceItWasChosenFor() {
        using var fixture = MenuFixture.Build();
        foreach (var spaceId in new[] { fixture.Space, fixture.OtherSpace }) {
            var history = Choosable(fixture.Answer(new UtilitySurfaceMenu(fixture.Workspace, fixture.Window, spaceId,
                UtilitySurface.Archive)).Rows).Single(row => row.Choice is UtilitySurfaceMenuChoice { Surface: var surface }
                && surface == UtilitySurface.History);
            var requested = Assert.IsType<PlatformActionRequested>(Assert.Single(fixture.Choose(history.Choice)));
            Assert.Equal(new ChooseUtilitySurface(spaceId, UtilitySurface.History), requested.Action);
            Assert.Equal(fixture.Window, requested.WindowId);
        }
    }

    /// Choosing a dimmed row of a selection's menu says why the core refuses
    /// it, as the Mac shows it in the selection's message; a tab's dimmed rows
    /// say nothing, as the Mac's sidebar leaves a refusal unsaid.
    [Fact]
    public void ARefusalIsAnnouncedOnlyForTheRowsThatAnnounceOne() {
        using var fixture = MenuFixture.Build();
        var splitSelection = fixture.Answer(new SelectionContextMenu(fixture.Workspace, fixture.Window, fixture.Space,
            [fixture.Second, fixture.Third], []));
        var pin = Choosable(splitSelection.Rows).Single(row => row.Choice is SelectionMenuChoice { Action: var action }
            && action == SelectionMenuAction.Pin);
        Assert.False(pin.IsEnabled);
        var announced = Assert.Single(fixture.Choose(pin.Choice));
        Assert.IsType<CannotPinSplit>(Assert.IsType<ShowRejectionNotice>(Assert.IsType<PlatformActionRequested>(announced).Action)
            .Rejection);

        var dimmed = Choosable(fixture.Answer(new TabContextMenu(fixture.Workspace, fixture.Window, fixture.Space, fixture.Second,
            InterfaceLayoutDirection.LeftToRight)).Rows).Where(row => !row.IsEnabled).ToList();
        Assert.NotEmpty(dimmed);
        foreach (var row in dimmed) Assert.Empty(fixture.Choose(row.Choice));
    }

    [Fact]
    public void SelectionShortcutsApplyTheBatchRulesWhenThePicksIncludeAFolder() {
        using var fixture = MenuFixture.Build(DevicePlatform.Windows);
        Guid[] tabs = [fixture.Second, fixture.Third, fixture.Pinned];
        Guid[] folders = [fixture.Folder];
        var selection = fixture.Device.Query(new SelectionPreview(fixture.Workspace, fixture.Space, tabs, folders)).Selection;
        var menu = fixture.Answer(new SelectionContextMenu(fixture.Workspace, fixture.Window, fixture.Space, tabs, folders));
        var offered = Actions<SelectionMenuChoice, SelectionMenuAction>(menu, choice => choice.Action);

        IReadOnlyList<PlatformAction> Run(SelectionMenuAction action) {
            Assert.DoesNotContain(action, offered);
            return PlatformActionsIn(fixture.Choose(new SelectionMenuChoice(fixture.Workspace, fixture.Space, selection, action)));
        }

        var copied = Assert.IsType<CopyLinkUrls>(Assert.Single(Run(SelectionMenuAction.CopyLinks)));
        Assert.Equal(4, copied.Links.Count);
        Assert.Contains(copied.Links, link => link.CleanedUrl == "https://filed.example/");
        foreach (var action in new[] { SelectionMenuAction.Duplicate, SelectionMenuAction.Delete, SelectionMenuAction.Archive }) {
            var refused = Assert.IsType<ShowRejectionNotice>(Assert.Single(Run(action)));
            Assert.IsType<SelectionHoldsFolders>(refused.Rejection);
        }
    }

    /// Duplicating picks selects the copies; filing them into a folder or
    /// pinning them keeps the same picks, folders too; deleting them clears
    /// the selection. Each names the revision the choice came from.
    [Fact]
    public void ActingOnASelectionAsksTheWindowToSelectExactlyWhatTheRowLeaves() {
        const int revision = 7;
        using (var fixture = MenuFixture.Build()) {
            var duplicate = SelectionRow(fixture, [fixture.Shown, fixture.Filed], [], SelectionMenuAction.Duplicate);
            var changes = fixture.Choose(duplicate, revision);
            IReadOnlyList<Guid> copies = [.. changes.OfType<TabCopied>().Select(copy => copy.CopyTabId)];
            Assert.Equal(2, copies.Count);
            var selected = Assert.IsType<ReselectSidebarItems>(Assert.Single(PlatformActionsIn(changes)));
            Assert.Equal(fixture.Space, selected.SpaceId);
            Assert.Equal(copies, selected.TabIds);
            Assert.Empty(selected.FolderIds);
            Assert.Equal(revision, selected.ExpectedRevision);
            Assert.All(copies, copy => Assert.Contains(fixture.Device.Authority.Current.Space(fixture.Space)!.Tabs, tab => tab.Id == copy));
        }
        using (var fixture = MenuFixture.Build()) {
            var answer = fixture.Answer(new SelectionContextMenu(fixture.Workspace, fixture.Window, fixture.Space, [fixture.Shown],
                [fixture.Folder]));
            var filing = Choosable(answer.Rows).Select(row => row.Choice).OfType<SelectionToFolderChoice>()
                .Single(choice => choice.FolderId == fixture.SavedFolder);
            var selected = Assert.IsType<ReselectSidebarItems>(Assert.Single(PlatformActionsIn(fixture.Choose(filing, revision))));
            Assert.Equal(fixture.Space, selected.SpaceId);
            Assert.Equal(revision, selected.ExpectedRevision);
            Assert.Equal([fixture.Shown], selected.TabIds);
            Assert.Equal([fixture.Folder], selected.FolderIds);
            Assert.Equal(fixture.SavedFolder,
                fixture.Device.Authority.Current.Space(fixture.Space)!.Folders.Single(folder => folder.Id == fixture.Folder).ParentId);
        }
        using (var fixture = MenuFixture.Build()) {
            var pin = SelectionRow(fixture, [fixture.Filed], [], SelectionMenuAction.Pin);
            var selected = Assert.IsType<ReselectSidebarItems>(Assert.Single(PlatformActionsIn(fixture.Choose(pin, revision))));
            Assert.Equal([fixture.Filed], selected.TabIds);
            Assert.Empty(selected.FolderIds);
            Assert.Equal(TabPlacement.Pinned,
                fixture.Device.Authority.Current.Space(fixture.Space)!.Tabs.Single(tab => tab.Id == fixture.Filed).Placement);
        }
        using (var fixture = MenuFixture.Build()) {
            var delete = SelectionRow(fixture, [fixture.Shown, fixture.Pinned], [], SelectionMenuAction.Delete);
            Assert.Equal([new ClearSidebarSelection(fixture.Space, revision)], PlatformActionsIn(fixture.Choose(delete, revision)));
            Assert.DoesNotContain(fixture.Device.Authority.Current.Space(fixture.Space)!.Tabs,
                tab => tab.Id == fixture.Shown || tab.Id == fixture.Pinned);
        }
    }

    /// The sidebar's own selection rows show only where the platform's menus
    /// select, Stop Sharing only where it shares tabs, splitting where the
    /// platform splits, extension side panels only where the platform hosts
    /// them, a compact header's settings only on a compact shell, the menu bar
    /// only where there is one, and a finished file goes only where the
    /// platform takes files; a gated row sent anyway changes nothing.
    [Fact]
    public void RowsACapabilityGatesAreAbsentOnAPlatformWithoutIt() {
        IReadOnlyList<TabMenuAction> TabActions(MenuFixture fixture) => Actions<TabMenuChoice, TabMenuAction>(fixture.Answer(
            new TabContextMenu(fixture.Workspace, fixture.Window, fixture.Space, fixture.Shown, InterfaceLayoutDirection.LeftToRight,
                IsShared: true)), choice => choice.Action);
        IReadOnlyList<SelectionMenuAction> SelectionActions(MenuFixture fixture) => Actions<SelectionMenuChoice, SelectionMenuAction>(
            fixture.Answer(new SelectionContextMenu(fixture.Workspace, fixture.Window, fixture.Space,
                [fixture.Shown, fixture.Second], [])), choice => choice.Action);
        IReadOnlyList<FolderMenuAction> FolderActions(MenuFixture fixture) => Actions<FolderMenuChoice, FolderMenuAction>(
            fixture.Answer(new FolderContextMenu(fixture.Workspace, fixture.Window, fixture.Space, fixture.Folder)), choice => choice.Action);
        IReadOnlyList<SpaceMenuAction> HeaderActions(MenuFixture fixture) => Actions<SpaceMenuChoice, SpaceMenuAction>(
            fixture.Answer(new SpaceHeaderMenu(fixture.Workspace, fixture.Window, fixture.Space)), choice => choice.Action);
        IReadOnlyList<ExtensionMenuAction> ExtensionActions(MenuFixture fixture) => Actions<ExtensionMenuChoice, ExtensionMenuAction>(
            fixture.Answer(new ExtensionActionMenu(fixture.Window, fixture.Space, EngineKind.Chromium, "reader",
                OffersSidePanel: true)), choice => choice.Action);
        IReadOnlyList<DownloadDestination> Destinations(MenuFixture fixture) => [
            .. Actions<DownloadDestinationChoice, DownloadDestination>(fixture.Answer(new DownloadRowMenu(fixture.Workspace,
                fixture.Window, fixture.Space, fixture.Finished)), choice => choice.Destination),
            .. Actions<DownloadDestinationChoice, DownloadDestination>(fixture.Answer(new DownloadFileMenu(fixture.Workspace,
                fixture.Window, fixture.Space, fixture.Finished)), choice => choice.Destination)
        ];
        MenuChoice Destination(MenuFixture fixture, DownloadDestination destination) =>
            new DownloadDestinationChoice(fixture.Workspace, fixture.Space, fixture.Finished, destination);

        using (var mac = MenuFixture.Build()) {
            var tab = TabActions(mac);
            Assert.DoesNotContain(TabMenuAction.AddToSelection, tab);
            Assert.DoesNotContain(TabMenuAction.SelectAllTabs, tab);
            Assert.Contains(TabMenuAction.StopSharing, tab);
            Assert.Contains(TabMenuAction.SplitWithCurrentTab, tab);
            Assert.Contains(SelectionMenuAction.CombineInSplitView, SelectionActions(mac));
            Assert.Contains(ExtensionMenuAction.OpenSidePanel, ExtensionActions(mac));
            Assert.DoesNotContain(FolderMenuAction.AddToSelection, FolderActions(mac));
            Assert.DoesNotContain(SpaceMenuAction.OpenSettings, HeaderActions(mac));
            Assert.NotEmpty(mac.Answer(new MainMenuBar(mac.Window, mac.Page)).Rows);
            Assert.Empty(mac.Choose(new TabMenuChoice(mac.Workspace, mac.Space, mac.Shown, TabMenuAction.AddToSelection)));
            Assert.Contains(DownloadDestination.RevealInFinder, Destinations(mac));
            Assert.DoesNotContain(DownloadDestination.RevealInExplorer, Destinations(mac));
            Assert.DoesNotContain(DownloadDestination.QuickLook, Destinations(mac));
            Assert.Empty(mac.Choose(Destination(mac, DownloadDestination.RevealInExplorer)));
        }
        using (var windows = MenuFixture.Build(DevicePlatform.Windows)) {
            var tab = TabActions(windows);
            Assert.Contains(TabMenuAction.AddToSelection, tab);
            Assert.Contains(TabMenuAction.SelectAllTabs, tab);
            Assert.Contains(TabMenuAction.StopSharing, tab);
            Assert.Contains(TabMenuAction.SplitWithCurrentTab, tab);
            Assert.Contains(SelectionMenuAction.CombineInSplitView, SelectionActions(windows));
            Assert.Contains(ExtensionMenuAction.OpenSidePanel, ExtensionActions(windows));
            Assert.Equal(new OpenExtensionSidePanel(windows.Space, "reader"),
                Assert.Single(PlatformActionsIn(windows.Choose(new ExtensionMenuChoice(windows.Space, EngineKind.Chromium,
                    "reader", ExtensionMenuAction.OpenSidePanel)))));
            Assert.DoesNotContain(ExtensionMenuAction.OpenSidePanel,
                Actions<ExtensionMenuChoice, ExtensionMenuAction>(windows.Answer(new ExtensionActionMenu(windows.Window,
                    windows.Space, EngineKind.Chromium, "reader")), choice => choice.Action));
            Assert.Contains(FolderMenuAction.AddToSelection, FolderActions(windows));
            Assert.Contains(FolderMenuAction.SelectAllItems, FolderActions(windows));
            Assert.Empty(windows.Answer(new MainMenuBar(windows.Window, windows.Page)).Rows);
            Assert.Contains(windows.Choose(new TabMenuChoice(windows.Workspace, windows.Space, windows.Shown, TabMenuAction.StopSharing)),
                change => change is PlatformActionRequested { Action: StopHostTabSharing });
            Assert.Contains(DownloadDestination.RevealInExplorer, Destinations(windows));
            Assert.Contains(DownloadDestination.Share, Destinations(windows));
            Assert.Contains(windows.Choose(Destination(windows, DownloadDestination.Share)),
                change => change is PlatformActionRequested { Action: BeginDownloadShare share }
                    && share.DownloadId == windows.Finished);
            Assert.DoesNotContain(DownloadDestination.RevealInFinder, Destinations(windows));
            Assert.Empty(windows.Choose(Destination(windows, DownloadDestination.RevealInFinder)));
        }
        using (var mobile = MenuFixture.Build(DevicePlatform.Mobile)) {
            Assert.Empty(mobile.Choose(new TabMenuChoice(mobile.Workspace, mobile.Space, mobile.Shown, TabMenuAction.StopSharing)));
            Assert.Contains(TabMenuAction.SplitWithCurrentTab, TabActions(mobile));
            Assert.Contains(SelectionMenuAction.CombineInSplitView, SelectionActions(mobile));
            Assert.Contains(ExtensionMenuAction.OpenSidePanel, ExtensionActions(mobile));
            Assert.Contains(SpaceMenuAction.OpenSettings, HeaderActions(mobile));
            Assert.Contains(DownloadDestination.QuickLook, Destinations(mobile));
            Assert.Contains(DownloadDestination.Share, Destinations(mobile));
            Assert.Contains(DownloadDestination.Files, Destinations(mobile));
            Assert.DoesNotContain(DownloadDestination.Open, Destinations(mobile));
            Assert.Empty(mobile.Choose(Destination(mobile, DownloadDestination.Open)));
        }
    }

    /// A saved folder's header button unloads its loaded tabs together and
    /// keeps them saved; the folder's menu doesn't list it, as on the Mac.
    [Fact]
    public void SavedFolderHeaderUnloadsItsLoadedTabsTogether() {
        var binding = new RecordingEngine();
        using var fixture = MenuFixture.Build(DevicePlatform.Windows, binding);
        var savedTabInFolder = fixture.Device.Authority.Current.Space(fixture.Space)!.Tabs
            .First(tab => tab.FolderId == fixture.SavedFolder).Id;
        var page = fixture.Device.ShowPage(fixture.Window, fixture.Space, savedTabInFolder,
            PageSnapshot.Blank with { Url = "https://saved.example/", Title = "Saved" });

        var menu = fixture.Answer(new FolderContextMenu(fixture.Workspace, fixture.Window, fixture.Space, fixture.SavedFolder));
        Assert.DoesNotContain(menu.Rows.OfType<MenuActionRow>(),
            row => row.Choice is FolderMenuChoice { Action: var action } && action == FolderMenuAction.UnloadAllTabs);

        var unload = new FolderMenuChoice(fixture.Workspace, fixture.Space, fixture.SavedFolder, FolderMenuAction.UnloadAllTabs);
        Assert.Empty(fixture.Choose(unload).OfType<TabPagePutAway>());
        Assert.Equal(new CheckBeforeUnload(page), binding.Commands[^1]);

        var canceled = fixture.Device.Report(new BeforeUnloadAnswered(page, Proceeds: false));
        Assert.Empty(canceled.OfType<TabPagePutAway>());

        Assert.Empty(fixture.Choose(unload).OfType<TabPagePutAway>());
        var allowed = fixture.Device.Report(new BeforeUnloadAnswered(page, Proceeds: true));
        Assert.Contains(allowed.OfType<TabPagePutAway>(), putAway => putAway.TabId == savedTabInFolder);
        Assert.Contains(fixture.Device.Authority.Current.Space(fixture.Space)!.Tabs, tab => tab.Id == savedTabInFolder);
    }

    /// A page's navigation history menu lists at most 12 valid entries nearest
    /// first, titling blank entries by host, and falls back to its empty note
    /// when there are none.
    [Fact]
    public void NavigationHistoryMenuLimitsEntriesAndFallsBackToHost() {
        using var fixture = MenuFixture.Build(DevicePlatform.Windows);
        var entries = Enumerable.Range(1, 15)
            .Select(index => new PageHistoryEntry(Guid.NewGuid(), $"https://site-{index}.example/path",
                index == 15 ? "   " : $"Page {index}"))
            .Append(new PageHistoryEntry(Guid.NewGuid(), "https://current.example/", "Current"))
            .ToList();
        fixture.Device.Report(new PageHistoryReported(fixture.Page, entries, Current: 15));

        var back = fixture.Answer(new NavigationHistoryMenu(fixture.Window, fixture.Page, HistoryMenuDirection.Back));
        var items = back.Rows.OfType<MenuActionRow>().Where(row => row.Choice is HistoryEntryChoice).ToList();
        Assert.Equal(12, items.Count);
        Assert.Equal(new MenuLiteralTitle("site-15.example"), items[0].Title);
        Assert.Equal(new MenuLiteralTitle("Page 4"), items[^1].Title);

        var forward = fixture.Answer(new NavigationHistoryMenu(fixture.Window, fixture.Page, HistoryMenuDirection.Forward));
        Assert.Contains(forward.Rows.OfType<MenuNoteRow>(), note => note.Title == MenuLabel.NoLaterPages.Plain());
    }

    /// The Space switcher ohm menu moves a Space left or right across the
    /// workspace's order, dimming whichever edge has no neighbor.
    [Fact]
    public void SpacePickerOhmMenuMovesSpaceLeftAndRight() {
        using var fixture = MenuFixture.Build(DevicePlatform.Windows);
        var first = fixture.Answer(new SpacePickerOhmMenu(fixture.Workspace, fixture.Window, fixture.Space));
        var left = Assert.Single(first.Rows.OfType<MenuActionRow>(),
            row => row.Choice is SpaceMenuChoice { Action: var action } && action == SpaceMenuAction.MovePickerLeft);
        var right = Assert.Single(first.Rows.OfType<MenuActionRow>(),
            row => row.Choice is SpaceMenuChoice { Action: var action } && action == SpaceMenuAction.MovePickerRight);
        Assert.False(left.IsEnabled);
        Assert.True(right.IsEnabled);

        fixture.Choose(right.Choice);
        Assert.Equal([fixture.OtherSpace, fixture.Space], fixture.Device.Authority.Current.Spaces.Select(space => space.Id));
    }

    /// A page's context menu holds Ohm's rows as the Mac places them around
    /// its engine's: for a web link, Peek, Split View and the other Spaces
    /// under Open Link in, then the selection's search, led by the engine's
    /// new-tab row; each row does what it says in the window that chose it,
    /// and none is offered for an address Ohm doesn't open from a page.
    /// Windows, which opens Quick Windows as the Mac does, gets the same
    /// Spaces under Open Link in.
    [Fact]
    public void PageContentMenuPlacesOhmsRowsAroundTheEnginesAsTheMacDoes() {
        const string link = "https://linked.example/path";
        static IReadOnlyList<MenuChoice> Leading(PageContentMenuAnswer answer) => [.. Choosable(answer.Leading).Select(row => row.Choice)];

        using (var mac = MenuFixture.Build()) {
            mac.Device.Send(new ShowTab(mac.Window, mac.Space, mac.Shown));
            var answer = mac.Device.Query(new PageContentMenu(mac.Window, mac.Page, link, "ohm", IsMainFrame: true));
            Assert.True(answer.LeadsWithNewTab);
            Assert.Equal([
                new PageContentMenuChoice(mac.Page, link, "ohm", PageContentMenuAction.Peek),
                new PageContentMenuChoice(mac.Page, link, "ohm", PageContentMenuAction.SplitView),
                new PageLinkToSpaceChoice(mac.Page, link, mac.OtherSpace),
                new PageContentMenuChoice(mac.Page, link, "ohm", PageContentMenuAction.SearchSelection)
            ], Leading(answer));
            Assert.Equal(MenuLabel.OpenLinkIn.Plain(), Assert.IsType<MenuSubmenuRow>(answer.Leading[2]).Title);

            var peek = Assert.IsType<PlatformActionRequested>(Assert.Single(mac.Choose(Leading(answer)[0])));
            Assert.Equal(mac.Window, peek.WindowId);
            Assert.Equal(new OpenLinkInPeek(mac.Page, link), peek.Action);
            var quick = Assert.IsType<PlatformActionRequested>(Assert.Single(mac.Choose(Leading(answer)[2])));
            Assert.Equal(new OpenQuickWindow(mac.OtherSpace, link), quick.Action);

            var other = mac.Device.Query(new PageContentMenu(mac.Window, mac.Page, "javascript:alert(1)", SelectionText: " ",
                IsMainFrame: true));
            Assert.Empty(other.Leading);
            Assert.Empty(mac.Choose(new PageContentMenuChoice(mac.Page, "javascript:alert(1)", null, PageContentMenuAction.Peek)));
        }
        using (var windows = MenuFixture.Build(DevicePlatform.Windows, new RecordingEngine())) {
            windows.Device.Send(new ShowTab(windows.Window, windows.Space, windows.Shown));
            var query = new PageContentMenu(windows.Window, windows.Page, link, SelectionText: null, IsMainFrame: true);
            var answer = windows.Device.Query(query);
            Assert.Equal([
                new PageContentMenuChoice(windows.Page, link, null, PageContentMenuAction.Peek),
                new PageContentMenuChoice(windows.Page, link, null, PageContentMenuAction.SplitView),
                new PageLinkToSpaceChoice(windows.Page, link, windows.OtherSpace)
            ], Leading(answer));
            var quick = Assert.IsType<PlatformActionRequested>(Assert.Single(
                windows.Choose(new PageLinkToSpaceChoice(windows.Page, link, windows.OtherSpace))));
            Assert.Equal(new OpenQuickWindow(windows.OtherSpace, link), quick.Action);
            Assert.Equal(new PageContentMenuChoice(windows.Page, link, null, PageContentMenuAction.BlockElement),
                Assert.Single(Choosable(answer.Trailing)).Choice);
            var iframe = windows.Device.Query(query with { IsMainFrame = false });
            Assert.Empty(iframe.Trailing);
            Assert.Equal(Leading(answer), Leading(iframe));
            windows.Device.Send(new ShowTab(windows.Window, windows.Space, windows.Filed));
            Assert.Empty(windows.Choose(Leading(answer)[0]));
            Assert.Empty(windows.Choose(new PageLinkToSpaceChoice(windows.Page, link, windows.OtherSpace)));
        }
    }

    /// A platform without a menu bar gets the Mac's menu bar folded into one
    /// menu: the application's rows first, ending with Quit Ohm, which asks
    /// the window to quit, then each menu of commands as a
    /// submenu with Edit after File and Window after the rest, full screen
    /// ending View and named for the window's state, and Getting Started
    /// last. Its standard rows ask the window to do what they say; the Mac,
    /// whose menu bar holds them, gets none and ignores one sent anyway.
    [Fact]
    public void EditablePageSpellingMenuSharesTheDevicePreference() {
        using var fixture = MenuFixture.Build(DevicePlatform.Windows, new RecordingEngine());
        fixture.Device.Send(new ShowTab(fixture.Window, fixture.Space, fixture.Shown));
        var query = new PageContentMenu(fixture.Window, fixture.Page, LinkUrl: null, SelectionText: null,
            IsMainFrame: true, CanCheckSpelling: true);

        MenuToggleRow Spelling() => Assert.IsType<MenuToggleRow>(
            Assert.Single(Assert.Single(fixture.Device.Query(query).Trailing.OfType<MenuSubmenuRow>()).Items));

        var off = Spelling();
        Assert.False(off.IsChecked);
        fixture.Choose(off.Choice);

        Assert.True(fixture.Device.Query(new AppPreferencesOf(fixture.Workspace)).ChecksSpelling);
        Assert.True(Spelling().IsChecked);
        Assert.DoesNotContain(fixture.Device.Query(query with { CanCheckSpelling = false }).Trailing,
            row => row is MenuSubmenuRow);
    }

    [Fact]
    public void AppMenuFoldsTheMenuBarIntoOneMenuOnAPlatformWithoutOne() {
        using (var windows = MenuFixture.Build(DevicePlatform.Windows)) {
            var rows = windows.Answer(new AppMenu(windows.Window, windows.Page, IsFullScreen: true, IsMaximized: true)).Rows;
            var titles = rows.Select(row => row switch {
                MenuActionRow action => action.Title,
                MenuSubmenuRow submenu => submenu.Title,
                _ => null
            }).ToList();
            Assert.Equal([
                AppMenuAction.About.Label.Plain(), AppMenuAction.CheckForUpdates.Label.Plain(), null,
                AppMenuAction.Settings.Label.Plain(), null, MenuLabel.QuitOhm.Plain(), null,
                new MenuShortcutMenuTitle(ShortcutMenu.File), MenuLabel.Edit.Plain(),
                .. ShortcutMenu.All.Skip(1).Select(menu => (MenuTitle?)new MenuShortcutMenuTitle(menu)),
                MenuLabel.Window.Plain(), null, AppMenuAction.GettingStarted.Label.Plain()
            ], titles);
            MenuSubmenuRow Submenu(MenuTitle title) => rows.OfType<MenuSubmenuRow>().Single(row => row.Title == title);
            Assert.Equal(MenuLabel.ExitFullScreen.Plain(),
                Assert.IsType<MenuActionRow>(Submenu(new MenuShortcutMenuTitle(ShortcutMenu.View)).Items[^1]).Title);
            Assert.Contains(Submenu(MenuLabel.Window.Plain()).Items,
                row => row is MenuActionRow { Choice: StandardMenuChoice { Action: var action } } zoom
                    && action == StandardMenuAction.Zoom && zoom.Title == MenuLabel.Restore.Plain());

            var copy = Assert.IsType<PlatformActionRequested>(Assert.Single(windows.Choose(new StandardMenuChoice(StandardMenuAction.Copy))));
            Assert.Equal(new PerformStandardMenuAction(StandardMenuAction.Copy), copy.Action);
            var quit = Assert.IsType<PlatformActionRequested>(Assert.Single(windows.Choose(new StandardMenuChoice(StandardMenuAction.Quit))));
            Assert.Equal(new PerformStandardMenuAction(StandardMenuAction.Quit), quit.Action);
        }
        using (var mac = MenuFixture.Build()) {
            Assert.Empty(mac.Answer(new AppMenu(mac.Window, mac.Page)).Rows);
            Assert.Empty(mac.Choose(new StandardMenuChoice(StandardMenuAction.Copy)));
        }
    }
    #endregion

    #region Actions - Reading menus

    /// Every row of `rows` a person can choose, submenus' too, in the order
    /// the menu shows them, with whether it is enabled.
    private static IReadOnlyList<(MenuChoice Choice, bool IsEnabled)> Choosable(IReadOnlyList<MenuRow> rows) => [
        .. rows.SelectMany(row => new[] { row }.OfType<MenuActionRow>().Select(action => (action.Choice, action.IsEnabled))
            .Concat(new[] { row }.OfType<MenuToggleRow>().Select(toggle => (toggle.Choice, toggle.IsEnabled)))
            .Concat(new[] { row }.OfType<MenuSubmenuRow>().SelectMany(submenu => Choosable(submenu.Items))))
    ];

    /// The members of the rows of `answer` whose choices are `TChoice`.
    private static IReadOnlyList<TAction> Actions<TChoice, TAction>(MenuAnswer answer, Func<TChoice, TAction> action) =>
        [.. Choosable(answer.Rows).Select(row => row.Choice).OfType<TChoice>().Select(action)];

    /// Whether `change` only asks a window to say why the core refused a row.
    private static bool Announces(Change change) => change is PlatformActionRequested { Action: ShowRejectionNotice };

    /// The choice of the row `action` of the menu of the picks `tabIds` and
    /// `folderIds`, which is enabled.
    private static MenuChoice SelectionRow(MenuFixture fixture, IReadOnlyList<Guid> tabIds, IReadOnlyList<Guid> folderIds,
        SelectionMenuAction action) {
        var row = Choosable(fixture.Answer(new SelectionContextMenu(fixture.Workspace, fixture.Window, fixture.Space, tabIds, folderIds))
            .Rows).Single(candidate => candidate.Choice is SelectionMenuChoice choice && choice.Action == action);
        Assert.True(row.IsEnabled);
        return row.Choice;
    }

    #endregion
}

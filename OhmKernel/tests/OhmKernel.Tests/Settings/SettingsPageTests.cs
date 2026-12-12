using OhmKernel.Application;
using OhmKernel.Contracts;
using OhmKernel.Native;

using Xunit;

namespace OhmKernel.Tests;

/// The Settings pages the core describes: which groups and rows each platform
/// offers in order, what the engines and the operating system gate, that
/// every commit a page carries changes its own row's value and no other, and
/// that a group that resets together puts back exactly the rows that moved.
public sealed partial class BrowserContractsTests {
    #region Static Variables

    public static TheoryData<string> SettingsPlatforms { get; } = [.. DevicePlatform.All.Select(platform => platform.Name)];

    #endregion

    #region Actions - Rows Each Platform Offers

    [Fact]
    public void MacGeneralAndTabsPagesOfferTheMacsRowsInOrder() {
        using var device = SettingsDevice(DevicePlatform.Desktop);
        TranslateAutomatically(device);

        var general = SettingsPage(device, SettingsDestination.General);
        AssertLayout([
            (SettingsSection.DefaultBrowser, [SettingsItem.DefaultBrowser]),
            (SettingsSection.Startup, [SettingsItem.StartupBehavior, SettingsItem.DefaultSpace]),
            (SettingsSection.Translation, [SettingsItem.OffersTranslation, SettingsItem.AutomaticallyTranslates]),
            (SettingsSection.TranslationLanguages, [SettingsItem.TranslationLanguages]),
            (SettingsSection.Webpages, [SettingsItem.ChecksSpelling]),
            (SettingsSection.PictureInPicture, [
                SettingsItem.PictureInPicturePreview, SettingsItem.ShowsPictureInPictureBorder,
                SettingsItem.UsesSquarePictureInPictureCorners, SettingsItem.AutomaticallyEntersPictureInPicture,
                SettingsItem.FloatsVideoOnAppSwitch, SettingsItem.FloatsVideoOnDesktopSwitch, SettingsItem.FloatsMutedVideo,
                SettingsItem.RedocksVideoOnFocus
            ]),
            (SettingsSection.Developer, [SettingsItem.AutomaticallyShowsDeveloperToolbar]),
            (SettingsSection.Quitting, [SettingsItem.ConfirmsQuit])
        ], general);
        Assert.Equal(new SettingsFootnoteText(SettingsFootnote.TranslationLanguagesInSystemSettings),
            Section(general, SettingsSection.TranslationLanguages).Footer);

        AssertLayout([
            (SettingsSection.NewTabs, [
                SettingsItem.FocusesNewTabs, SettingsItem.FollowsMovedTabs, SettingsItem.NewTabPosition, SettingsItem.NewTabsJoinFolder
            ]),
            (SettingsSection.PinnedAndSavedTabs, [
                SettingsItem.PinnedTabClose, SettingsItem.SavedTabClose, SettingsItem.UnloadedSavedTabsStay,
                SettingsItem.SavedTabFaviconReturnsToSavedUrl
            ]),
            (SettingsSection.SplitView, [SettingsItem.SplitFocusFollowsMouse]),
            (SettingsSection.Switching, [SettingsItem.ShowsRecentTabs]),
            (SettingsSection.Tidy, [SettingsItem.TabTidying]),
            (SettingsSection.SidebarWidgets, [SettingsItem.SidebarWidgets])
        ], SettingsPage(device, SettingsDestination.Tabs));
    }

    [Fact]
    public void IPhoneAndIPadGeneralAndTabsPagesOfferTheirRowsInOrder() {
        using var device = SettingsDevice(DevicePlatform.Mobile);
        TranslateAutomatically(device);

        var general = SettingsPage(device, SettingsDestination.General);
        AssertLayout([
            (SettingsSection.DefaultBrowser, [SettingsItem.DefaultBrowser]),
            (SettingsSection.Startup, [SettingsItem.StartsOnNewTab, SettingsItem.DefaultSpace]),
            (SettingsSection.Sidebar, [SettingsItem.AllowsFloatingSidebar]),
            (SettingsSection.Translation, [SettingsItem.OffersTranslation, SettingsItem.AutomaticallyTranslates]),
            (SettingsSection.TranslationLanguages, [SettingsItem.TranslationLanguages])
        ], general);
        Assert.Equal(new SettingsFootnoteText(SettingsFootnote.TranslationLanguagesInTranslateApp),
            Section(general, SettingsSection.TranslationLanguages).Footer);

        AssertLayout([
            (SettingsSection.NewTabs, [
                SettingsItem.FocusesNewTabs, SettingsItem.FollowsMovedTabs, SettingsItem.NewTabPosition, SettingsItem.NewTabsJoinFolder
            ]),
            (SettingsSection.PinnedAndSavedTabs, [SettingsItem.PinnedTabClose, SettingsItem.SavedTabClose, SettingsItem.UnloadedSavedTabsStay]),
            (SettingsSection.Tidy, [SettingsItem.TabTidying]),
            (SettingsSection.SidebarWidgets, [SettingsItem.SidebarWidgets])
        ], SettingsPage(device, SettingsDestination.Tabs));
    }

    [Fact]
    public void WindowsGeneralAndTabsPagesOfferOnlyTheRowsItsInterfaceHasBuilt() {
        using var device = SettingsDevice(DevicePlatform.Windows);
        TranslateAutomatically(device);

        AssertLayout([
            (SettingsSection.DefaultBrowser, [SettingsItem.DefaultBrowser]),
            (SettingsSection.Startup, [SettingsItem.StartupBehavior, SettingsItem.DefaultSpace]),
            (SettingsSection.Webpages, [SettingsItem.ChecksSpelling]),
            (SettingsSection.PictureInPicture, [
                SettingsItem.AutomaticallyEntersPictureInPicture, SettingsItem.FloatsMutedVideo, SettingsItem.RedocksVideoOnFocus
            ]),
            (SettingsSection.Developer, [SettingsItem.AutomaticallyShowsDeveloperToolbar]),
            (SettingsSection.Quitting, [SettingsItem.ConfirmsQuit])
        ], SettingsPage(device, SettingsDestination.General));

        AssertLayout([
            (SettingsSection.NewTabs, [
                SettingsItem.FocusesNewTabs, SettingsItem.FollowsMovedTabs, SettingsItem.NewTabPosition, SettingsItem.NewTabsJoinFolder
            ]),
            (SettingsSection.PinnedAndSavedTabs, [
                SettingsItem.PinnedTabClose, SettingsItem.SavedTabClose, SettingsItem.UnloadedSavedTabsStay,
                SettingsItem.SavedTabFaviconReturnsToSavedUrl
            ]),
            (SettingsSection.SplitView, [SettingsItem.SplitFocusFollowsMouse]),
            (SettingsSection.Switching, [SettingsItem.ShowsRecentTabs]),
            (SettingsSection.SidebarWidgets, [SettingsItem.ShowsNowPlaying])
        ], SettingsPage(device, SettingsDestination.Tabs));
    }

    #endregion

    #region Actions - Engines and the Operating System

    [Fact]
    public void TranslationRowsNeedAnEngineThatTranslatesAndAutomaticTranslationNeedsTheSystem() {
        using var withoutTranslation = SettingsDevice(DevicePlatform.Desktop, capabilities: []);
        TranslateAutomatically(withoutTranslation);
        var general = SettingsPage(withoutTranslation, SettingsDestination.General);
        Assert.DoesNotContain(general.Sections, section => section.Section == SettingsSection.Translation);
        Assert.DoesNotContain(general.Sections, section => section.Section == SettingsSection.TranslationLanguages);

        using var olderSystem = SettingsDevice(DevicePlatform.Desktop);
        TranslateAutomatically(olderSystem);
        var answer = olderSystem.Query(new SettingsPageContent(SettingsDestination.General, olderSystem.Workspace, SystemFeatures: []));
        Assert.Equal([SettingsItem.OffersTranslation], Section(answer, SettingsSection.Translation).Rows.Select(row => row.Item));
        Assert.DoesNotContain(answer.Sections, section => section.Section == SettingsSection.TranslationLanguages);
    }

    #endregion

    #region Actions - Commits

    [Theory]
    [MemberData(nameof(SettingsPlatforms))]
    public void EveryCommitOnTheGeneralAndTabsPagesChangesItsOwnRowAndNoOther(string platformName) {
        var platform = DevicePlatform.Named(platformName)!;
        using var device = SettingsDevice(platform);
        foreach (var destination in new[] { SettingsDestination.General, SettingsDestination.Tabs }) {
            var rows = SettingsPage(device, destination).Sections.SelectMany(section => section.Rows)
                .Where(row => row.Control is not SettingsSurfaceControl);
            foreach (var row in rows) {
                // A switch is turned the other way, and each option of a menu
                // is chosen in turn, from the page as it stands each time.
                int commits = row.Control is SettingsMenuControl menu ? menu.Options.Count : 1;
                for (int index = 0; index < commits; index++) {
                    var before = RowValues(device);
                    var current = Row(SettingsPage(device, destination), row.Item);
                    var (commit, expected) = Commit(current.Control, index);
                    device.Send(Assert.IsType<SettingsImmediateCommit>(commit).Intent);

                    var after = RowValues(device);
                    Assert.Equal(expected, after[row.Item]);
                    Assert.All(before.Keys.Where(item => item != row.Item && after.ContainsKey(item)),
                        item => Assert.Equal(before[item], after[item]));
                }
            }
        }
    }

    [Fact]
    public void EachAppPreferenceSwitchSetsItsOwnValueAndLeavesTheOthers() {
        using var device = SettingsDevice(DevicePlatform.Desktop);
        foreach (var choice in AppPreferenceSwitch.All) {
            var before = device.Authority.Preferences(device.Authority.Current);
            bool wasOn = choice.IsOn(before);

            device.Send(new SetAppPreferenceSwitch(device.Workspace, choice, !wasOn));

            var after = device.Authority.Preferences(device.Authority.Current);
            Assert.NotEqual(wasOn, choice.IsOn(after));
            Assert.Equal(before, choice.Setting(after, wasOn));
        }
    }

    /// A private workspace keeps no app preferences of its own, so it follows
    /// the persistent session's, as Ask before quitting does when the private
    /// window quits.
    [Fact]
    public void APrivateWorkspaceFollowsThePersistentSessionsAppPreferences() {
        using var app = new OhmApp(new AppConfiguration(null, DevicePlatform.Windows));
        var persistent = Guid.NewGuid();
        app.Device.AttachPersistent(TestWorkspaces.Session(TwoSpaceSession()), legacySelection: null, persistent);
        // A private workspace starts with no app preferences, as its template does.
        var privateSeed = TwoSpaceSession();
        privateSeed.AsObject().Remove("appPreferences");
        var privateWorkspace = TestWorkspaces.Open(app, privateSeed, WorkspaceKind.Private);
        Assert.False(app.Query(new AppPreferencesOf(privateWorkspace)).ConfirmsQuit);

        var owner = app.Query(new AppPreferenceOwnerOf(privateWorkspace));
        Assert.Equal(persistent, owner);
        app.Send(new SetAppPreferenceSwitch(owner, AppPreferenceSwitch.ConfirmsQuit, IsOn: true));

        Assert.True(app.Query(new AppPreferencesOf(privateWorkspace)).ConfirmsQuit);
        Assert.True(app.Query(new AppPreferencesOf(persistent)).ConfirmsQuit);
    }

    [Fact]
    public void AConfirmedCommitReachesThePlatformWithItsTextsAndTheIntentItSendsBack() {
        using var device = SettingsDevice(DevicePlatform.Desktop);
        SettingsCommit commit = new SettingsConfirmedCommit(new SettingsItemTitleText(SettingsItem.ConfirmsQuit),
            new SettingsFootnoteText(SettingsFootnote.LocalPages), new SettingsLiteralText("Turn On"), IsDestructive: true,
            new SetAppPreferenceSwitch(device.Workspace, AppPreferenceSwitch.ConfirmsQuit, IsOn: true));

        var writer = new WireWriter();
        ContractCodec.WriteSettingsCommit(writer, commit);
        var reader = new WireReader(writer.WrittenSpan.ToArray());
        var received = Assert.IsType<SettingsConfirmedCommit>(ContractCodec.ReadSettingsCommit(reader));
        reader.EnsureEnd();

        Assert.Equal(commit, received);
        device.Send(received.Intent);
        Assert.True(device.Authority.Preferences(device.Authority.Current).ConfirmsQuit);
    }

    #endregion

    #region Actions - Group Resets

    /// A group that resets together answers a Reset only while one of its
    /// rows has moved off its default; sending it puts every moved row back,
    /// after which the group and its rows answer none.
    [Fact]
    public void AGroupThatResetsTogetherPutsBackEveryRowThatMoved() {
        using var device = SettingsDevice(DevicePlatform.Desktop);
        var group = new PeekSlidersGroup(device.Workspace);
        Assert.Null(device.Query(group).Reset);

        device.Send(new SetAppearanceNumber(AppearanceNumber.PeekSize, 0.9));
        device.Send(new SetAppearanceNumber(AppearanceNumber.PeekOpenLength, 500));
        var moved = device.Query(group);
        var reset = Assert.IsType<SettingsSequenceCommit>(moved.Reset);
        Assert.Equal(moved.Rows.Select(row => row.Reset), reset.Commits);

        foreach (var commit in reset.Commits) device.Send(Assert.IsType<SettingsImmediateCommit>(commit).Intent);
        var restored = device.Query(group);
        Assert.Equal([1.0, 240.0], restored.Rows.Select(row => Assert.IsType<SettingsNumberControl>(row.Control).Value));
        Assert.All(restored.Rows, row => Assert.Null(row.Reset));
        Assert.Null(restored.Reset);
    }

    #endregion

    #region Actions - Fixtures

    /// Peek's two sliders as one group that resets together, answered for
    /// `WorkspaceId` as a page answers its groups.
    private sealed record PeekSlidersGroup(Guid WorkspaceId) : Query<SettingsPageSection> {
        #region Static Variables

        private static readonly SettingsSectionDescription Description = new(SettingsSection.Peek, [
            new NumberRowDescription(SettingsItem.PeekSize, AppearanceNumber.PeekSize, SettingsReadout.Percent),
            new NumberRowDescription(SettingsItem.PeekOpenLength, AppearanceNumber.PeekOpenLength, SettingsReadout.Milliseconds)
        ], offersReset: true);

        #endregion

        #region Actions - Answering

        internal override SettingsPageSection Answer(OhmApp app) =>
            Description.Section(SettingsPageContext.Create(app, WorkspaceId, OperatingSystemFeature.All))!;

        #endregion
    }

    /// A device of `platform` over a session of two Spaces, whose engine
    /// offers `capabilities` beside the ones every engine must, every one
    /// unless named.
    private static TestDevice SettingsDevice(DevicePlatform platform, IReadOnlyList<EngineCapability>? capabilities = null) {
        var device = new TestDevice(TwoSpaceSession(), platform: platform);
        device.Register([.. capabilities ?? EngineCapability.All.Except(EngineCapability.Required)]);
        return device;
    }

    /// The page `destination` describes on a system that offers every
    /// operating-system feature.
    private static SettingsPageContentAnswer SettingsPage(TestDevice device, SettingsDestination destination) =>
        device.Query(new SettingsPageContent(destination, device.Workspace, OperatingSystemFeature.All));

    /// Turns automatic translation on, so its languages show where they are
    /// offered.
    private static void TranslateAutomatically(TestDevice device) =>
        device.Send(new SetAppPreferenceSwitch(device.Workspace, AppPreferenceSwitch.AutomaticallyTranslates, IsOn: true));

    private static SettingsPageSection Section(SettingsPageContentAnswer page, SettingsSection section) =>
        Assert.Single(page.Sections, candidate => candidate.Section == section);

    private static SettingsRow Row(SettingsPageContentAnswer page, SettingsItem item) =>
        Assert.Single(page.Sections.SelectMany(section => section.Rows), row => row.Item == item);

    private static void AssertLayout(IReadOnlyList<(SettingsSection Section, SettingsItem[] Items)> expected,
        SettingsPageContentAnswer page) {
        Assert.Equal(expected.Select(section => section.Section), page.Sections.Select(section => section.Section));
        Assert.All(expected.Zip(page.Sections),
            pair => Assert.Equal(pair.First.Items, pair.Second.Rows.Select(row => row.Item)));
    }

    /// The value every switch and menu row of both pages shows now: a switch
    /// on or off, and the index of a menu's chosen option.
    private static Dictionary<SettingsItem, string> RowValues(TestDevice device) =>
        new[] { SettingsDestination.General, SettingsDestination.Tabs }
            .SelectMany(destination => SettingsPage(device, destination).Sections.SelectMany(section => section.Rows))
            .Where(row => row.Control is not SettingsSurfaceControl)
            .ToDictionary(row => row.Item, row => Commit(row.Control, index: null).Expected);

    /// What changing a control commits, and the value its row shows after:
    /// turning a switch the other way, or choosing the menu option at
    /// `index`. With no index it answers the value the control shows now.
    private static (SettingsCommit? Commit, string Expected) Commit(SettingsControl control, int? index) {
        if (control is SettingsSwitchControl toggle)
            return index is null ? (null, toggle.IsOn.ToString()) : (toggle.Toggle, (!toggle.IsOn).ToString());
        var options = Assert.IsType<SettingsMenuControl>(control).Options;
        return index is { } chosen
            ? (options[chosen].Select, chosen.ToString())
            : (null, options.ToList().FindIndex(option => option.IsSelected).ToString());
    }

    #endregion
}

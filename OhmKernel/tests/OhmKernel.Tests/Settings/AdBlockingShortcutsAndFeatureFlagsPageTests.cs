using OhmKernel.Application;
using OhmKernel.Contracts;

using Xunit;

namespace OhmKernel.Tests;

/// The Ad Blocking, Shortcuts and Feature Flags pages the core describes:
/// which groups and rows each platform and engine offers in order, how
/// blocking off disables every row below its switch, how customizing a filter
/// list puts Customized beside the switch and gives its row a reset, and what
/// every commit and validation query sends.
public sealed partial class BrowserContractsTests {
    #region Actions - Ad Blocking

    [Theory]
    [MemberData(nameof(SettingsPlatforms))]
    public void AdBlockingPageOffersItsSectionsInOrderWithPlatformFootnotes(string platformName) {
        var platform = DevicePlatform.Named(platformName)!;
        using var device = SettingsDevice(platform);

        var page = SettingsPage(device, SettingsDestination.AdBlocking);

        AssertLayout([
            (SettingsSection.ContentBlocking, [SettingsItem.ContentBlocking, SettingsItem.FilterKinds]),
            (SettingsSection.FilterLists, [SettingsItem.FilterLists]),
            (SettingsSection.FilterListUpdates, [SettingsItem.FilterSchedule, SettingsItem.FilterListUpdates]),
            (SettingsSection.CustomFilterLists, [SettingsItem.CustomFilterLists]),
            (SettingsSection.CustomFilters, [SettingsItem.CustomFilters]),
            (SettingsSection.BlockingSites, [SettingsItem.BlockingSites])
        ], page);
        Assert.Equal(new SettingsFootnoteText(SettingsFootnote.CustomFilterListsSubscribe),
            Section(page, SettingsSection.CustomFilterLists).Footer);
        Assert.Equal(
            new SettingsFootnoteText(platform == DevicePlatform.Windows
                ? SettingsFootnote.CustomFiltersPlain
                : SettingsFootnote.CustomFiltersWithBlockElement),
            Section(page, SettingsSection.CustomFilters).Footer);
        Assert.Equal(
            new SettingsFootnoteText(platform == DevicePlatform.Windows
                ? SettingsFootnote.BlockingSitesFromSiteControls
                : SettingsFootnote.BlockingSitesFromPageMenu),
            Section(page, SettingsSection.BlockingSites).Footer);
    }

    [Fact]
    public void TurningBlockingOffDisablesTheRowsBelowIt() {
        using var device = SettingsDevice(DevicePlatform.Windows);
        SettingsSwitchControl Control(SettingsPageContentAnswer page) =>
            Assert.IsType<SettingsSwitchControl>(Row(page, SettingsItem.ContentBlocking).Control);

        var initial = SettingsPage(device, SettingsDestination.AdBlocking);
        Assert.True(Control(initial).IsOn);
        Assert.All(initial.Sections.SelectMany(section => section.Rows), row => Assert.True(row.IsEnabled));

        device.Send(Assert.IsType<SettingsImmediateCommit>(Control(initial).Toggle).Intent);
        var off = SettingsPage(device, SettingsDestination.AdBlocking);
        Assert.False(Control(off).IsOn);
        Assert.All(off.Sections.SelectMany(section => section.Rows),
            row => Assert.Equal(row.Item == SettingsItem.ContentBlocking, row.IsEnabled));
    }

    [Fact]
    public void CustomizingAFilterListNotesCustomizedWithAResetThatRestoresTheLists() {
        using var device = SettingsDevice(DevicePlatform.Windows);
        var blocking = Row(SettingsPage(device, SettingsDestination.AdBlocking), SettingsItem.ContentBlocking);
        Assert.Equal((null, null), (blocking.Note, blocking.Reset));

        device.Send(new SetFilterList(FilterList.EasyList, IsOn: false));
        var customized = Row(SettingsPage(device, SettingsDestination.AdBlocking), SettingsItem.ContentBlocking);
        Assert.Equal(new SettingsLabelText(SettingsLabel.Customized), customized.Note);

        device.Send(Assert.IsType<SettingsImmediateCommit>(customized.Reset).Intent);
        var restored = Row(SettingsPage(device, SettingsDestination.AdBlocking), SettingsItem.ContentBlocking);
        Assert.Equal((null, null), (restored.Note, restored.Reset));
    }

    [Fact]
    public void CheckingCustomFilterListReportsInvalidAddressAndListLimit() {
        using var device = SettingsDevice(DevicePlatform.Windows);

        var invalid = Assert.IsType<CustomFilterListRejected>(device.Query(new CheckCustomFilterList("http://example.com/list.txt")));
        Assert.Equal(new SettingsLabelText(SettingsLabel.EnterHttpsAddress), invalid.Message);

        Assert.IsType<CustomFilterListReady>(device.Query(new CheckCustomFilterList("https://example.com/list.txt")));

        for (int index = 0; index < Device.MaximumCustomFilterLists; index++) {
            device.Send(new AddCustomFilterList(Guid.NewGuid(), $"https://example.com/list-{index}.txt"));
        }

        var full = Assert.IsType<CustomFilterListRejected>(device.Query(new CheckCustomFilterList("https://example.com/extra.txt")));
        Assert.Equal(new SettingsCountText(SettingsLabel.CustomFilterListLimitReached, Device.MaximumCustomFilterLists),
            full.Message);
    }

    /// A phone's own list goes with its kind's switch, there alone.
    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public void AKindsSwitchTurnsOnWhatItsPlatformRecommends(bool isMobile) {
        using var device = SettingsDevice(isMobile ? DevicePlatform.Mobile : DevicePlatform.Desktop);
        FilterKindState Ads() => device.Query(new GetFilterLists()).Kinds.Single(state => state.Kind == ContentBlockKind.Ads);
        Assert.Equal(new(ContentBlockKind.Ads, IsOn: true, IsCustomized: false), Ads());
        device.Send(new SetFilterKind(ContentBlockKind.Ads, IsOn: false));
        device.Send(new SetFilterKind(ContentBlockKind.Ads, IsOn: true));
        Assert.Equal(new(ContentBlockKind.Ads, IsOn: true, IsCustomized: false), Ads());
        Assert.Equal(isMobile, device.Query(new GetFilterLists()).Lists.Single(state => state.List == FilterList.AdGuardMobile).IsOn);
    }

    #endregion

    #region Actions - Shortcuts

    [Fact]
    public void ShortcutsPageOffersItsSurfaceOnMacAndWindowsOnly() {
        using var mac = SettingsDevice(DevicePlatform.Desktop);
        AssertLayout([(SettingsSection.Shortcuts, [SettingsItem.Shortcuts])],
            SettingsPage(mac, SettingsDestination.Shortcuts));

        using var windows = SettingsDevice(DevicePlatform.Windows);
        AssertLayout([(SettingsSection.Shortcuts, [SettingsItem.Shortcuts])],
            SettingsPage(windows, SettingsDestination.Shortcuts));

        using var mobile = SettingsDevice(DevicePlatform.Mobile);
        Assert.Empty(SettingsPage(mobile, SettingsDestination.Shortcuts).Sections);
    }

    [Fact]
    public void CheckingShortcutAssignmentReturnsImmediateCommitConfirmationOrWarning() {
        using var windows = SettingsDevice(DevicePlatform.Windows);

        // Free chord returns an immediate AssignShortcut commit.
        var freeKeys = new KeyCombination("r", IsSpecialKey: false, ShortcutModifiers.Option | ShortcutModifiers.Shift);
        var accepted = Assert.IsType<ShortcutAssignmentAccepted>(
            windows.Query(new CheckShortcutAssignment(ShortcutCommand.ReloadPage, freeKeys, "Alt+Shift+R")));
        var assign = Assert.IsType<SettingsImmediateCommit>(accepted.Commit);
        Assert.Equal(new AssignShortcut(ShortcutCommand.ReloadPage, freeKeys), assign.Intent);

        // Chord held by another command returns a confirmed ReassignShortcut commit.
        var newTabKeys = new KeyCombination("t", IsSpecialKey: false, ShortcutModifiers.Command);
        var conflict = Assert.IsType<ShortcutAssignmentAccepted>(
            windows.Query(new CheckShortcutAssignment(ShortcutCommand.ReloadPage, newTabKeys, "Ctrl+T")));
        var confirm = Assert.IsType<SettingsConfirmedCommit>(conflict.Commit);
        Assert.Equal(new ReassignShortcut(ShortcutCommand.ReloadPage, newTabKeys), confirm.Intent);
        Assert.Equal(new SettingsLabelText(SettingsLabel.ShortcutAlreadyInUse), confirm.Title);
        Assert.Equal(new SettingsLabelText(SettingsLabel.ReplaceExistingShortcut), confirm.ConfirmTitle);

        // Unusable chord (or Windows key on Windows) returns the platform's warning.
        var winKey = new KeyCombination("r", IsSpecialKey: false, ShortcutModifiers.Control);
        var rejectedWindows = Assert.IsType<ShortcutAssignmentRejected>(
            windows.Query(new CheckShortcutAssignment(ShortcutCommand.ReloadPage, winKey, "Win+R")));
        Assert.Equal(new SettingsLabelText(SettingsLabel.InvalidShortcutWithCtrl), rejectedWindows.Message);

        using var mac = SettingsDevice(DevicePlatform.Desktop);
        var plainKey = new KeyCombination("r", IsSpecialKey: false, ShortcutModifiers.None);
        var rejectedMac = Assert.IsType<ShortcutAssignmentRejected>(
            mac.Query(new CheckShortcutAssignment(ShortcutCommand.ReloadPage, plainKey, "R")));
        Assert.Equal(new SettingsLabelText(SettingsLabel.InvalidShortcutWithCommand), rejectedMac.Message);
    }

    #endregion

    #region Actions - Feature Flags

    [Fact]
    public void MacWebKitFeatureFlagsPageOffersPerformanceControlsAndFlagSurface() {
        using var mac = SettingsDevice(DevicePlatform.Desktop);

        var full = SettingsPage(mac, SettingsDestination.FeatureFlags);
        AssertLayout([
            (SettingsSection.Performance, [SettingsItem.BackgroundTabActivity, SettingsItem.AllowsHighFrameRate]),
            (SettingsSection.EngineFeatureFlags, [SettingsItem.EngineFeatureFlags])
        ], full);

        // Without the high frame-rate OS feature, Allow 120 FPS is omitted.
        var without120 = mac.Query(new SettingsPageContent(SettingsDestination.FeatureFlags, mac.Workspace, SystemFeatures: []));
        AssertLayout([
            (SettingsSection.Performance, [SettingsItem.BackgroundTabActivity]),
            (SettingsSection.EngineFeatureFlags, [SettingsItem.EngineFeatureFlags])
        ], without120);

        // Background tab activity and Allow 120 FPS commits update PagePreferences.
        var activityControl = Assert.IsType<SettingsSegmentedControl>(Row(full, SettingsItem.BackgroundTabActivity).Control);
        Assert.Equal([true, false], activityControl.Options.Select(option => option.IsSelected));
        mac.Send(Assert.IsType<SettingsImmediateCommit>(activityControl.Options[1].Select).Intent);

        var fpsControl = Assert.IsType<SettingsSwitchControl>(Row(full, SettingsItem.AllowsHighFrameRate).Control);
        Assert.False(fpsControl.IsOn);
        mac.Send(Assert.IsType<SettingsImmediateCommit>(fpsControl.Toggle).Intent);

        var updated = SettingsPage(mac, SettingsDestination.FeatureFlags);
        Assert.Equal([false, true],
            Assert.IsType<SettingsSegmentedControl>(Row(updated, SettingsItem.BackgroundTabActivity).Control).Options
                .Select(option => option.IsSelected));
        Assert.True(Assert.IsType<SettingsSwitchControl>(Row(updated, SettingsItem.AllowsHighFrameRate).Control).IsOn);
    }

    [Fact]
    public void ChromiumFeatureFlagsPageOnMacAndWindowsOffersOnlyTheEngineFlagSurface() {
        using var macChromium = new TestDevice(TwoSpaceSession(), platform: DevicePlatform.Desktop);
        macChromium.Register(EngineKind.Chromium, EngineCapability.FeatureFlags);
        AssertLayout([(SettingsSection.EngineFeatureFlags, [SettingsItem.EngineFeatureFlags])],
            SettingsPage(macChromium, SettingsDestination.FeatureFlags));

        using var windowsChromium = new TestDevice(TwoSpaceSession(), platform: DevicePlatform.Windows);
        windowsChromium.Register(EngineKind.Chromium, EngineCapability.FeatureFlags);
        AssertLayout([(SettingsSection.EngineFeatureFlags, [SettingsItem.EngineFeatureFlags])],
            SettingsPage(windowsChromium, SettingsDestination.FeatureFlags));

        using var mobile = SettingsDevice(DevicePlatform.Mobile);
        Assert.Empty(SettingsPage(mobile, SettingsDestination.FeatureFlags).Sections);
    }

    #endregion
}

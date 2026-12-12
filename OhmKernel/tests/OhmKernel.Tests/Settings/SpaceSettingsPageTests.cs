using System.Reflection;
using System.Runtime.Loader;

using OhmKernel.Contracts;
using OhmKernel.Native;

using Xunit;

namespace OhmKernel.Tests;

/// A Space's Browsing and Privacy tabs and the Privacy page the core
/// describes: which rows each platform is offered, what each row's commit
/// sends, that a shorter retention asks first and a longer one does not, that
/// the Privacy page lists the window's Spaces and no others, and that every
/// change the Space's tab declares it is refreshed by changes what it shows.
public sealed partial class BrowserContractsTests {
    #region Actions - Rows Each Platform Offers

    [Fact]
    public void TheMacsSpaceTabsOfferTheMacsRowsInOrder() {
        using var device = SettingsDevice(DevicePlatform.Desktop);
        var space = FirstSpace(device);

        AssertLayout([
            (SettingsSection.SpaceBrowsing, [
                SettingsItem.SpaceSearch, SettingsItem.SpaceSearchSuggestions, SettingsItem.CurrentTabCleanup,
                SettingsItem.ArchiveCurrentTabsNow
            ]),
            (SettingsSection.SpaceAutofill, [SettingsItem.SpaceAutofill]),
            (SettingsSection.SpaceDownloads, [SettingsItem.AsksWhereToSaveDownloads, SettingsItem.DownloadLocation])
        ], SpaceTab(device, SettingsSpaceTab.Browsing, space));
        AssertLayout([
            (SettingsSection.SpaceLock, [SettingsItem.SpaceLock]),
            (SettingsSection.Keep, [SettingsItem.KeepsHistory, SettingsItem.KeepsArchivedTabs, SettingsItem.KeepsDownloadRecords]),
            (SettingsSection.SitePermissions, [SettingsItem.SavedSitePermissions]),
            (SettingsSection.WebsiteData, [SettingsItem.WebsiteData]),
            (SettingsSection.ClearBrowsingData, [SettingsItem.ClearBrowsingData])
        ], SpaceTab(device, SettingsSpaceTab.Privacy, space));
    }

    [Fact]
    public void WindowsSpaceTabsLeaveOutWhatNothingOnWindowsReads() {
        using var device = SettingsDevice(DevicePlatform.Windows);
        var space = FirstSpace(device);

        AssertLayout([
            (SettingsSection.SpaceBrowsing, [
                SettingsItem.SpaceSearch, SettingsItem.SpaceSearchSuggestions, SettingsItem.CurrentTabCleanup,
                SettingsItem.ArchiveCurrentTabsNow
            ]),
            (SettingsSection.SpaceDownloads, [SettingsItem.AsksWhereToSaveDownloads, SettingsItem.DownloadLocation])
        ], SpaceTab(device, SettingsSpaceTab.Browsing, space));
        AssertLayout([
            (SettingsSection.SpaceLock, [SettingsItem.SpaceLock]),
            (SettingsSection.Keep, [SettingsItem.KeepsHistory, SettingsItem.KeepsArchivedTabs, SettingsItem.KeepsDownloadRecords]),
            (SettingsSection.SitePermissions, [SettingsItem.SavedSitePermissions]),
            (SettingsSection.WebsiteData, [SettingsItem.WebsiteData]),
            (SettingsSection.ClearBrowsingData, [SettingsItem.ClearBrowsingData])
        ], SpaceTab(device, SettingsSpaceTab.Privacy, space));
    }

    [Fact]
    public void APrivateWindowsSpaceOffersNoLock() {
        using var device = SettingsDevice(DevicePlatform.Desktop);
        var workspace = device.Attach(TwoSpaceSession(), WorkspaceKind.Private);
        var space = device.Session(workspace).Current.Spaces[0].Id;

        var privacy = device.Query(new SettingsSpaceTabContent(SettingsSpaceTab.Privacy, workspace, space, OperatingSystemFeature.All));

        Assert.Equal([SettingsSection.Keep, SettingsSection.SitePermissions, SettingsSection.WebsiteData, SettingsSection.ClearBrowsingData],
            privacy.Sections.Select(section => section.Section));
    }

    [Fact]
    public void ExtensionsControlsAreDisabledForPrivateSpaces() {
        using var device = SettingsDevice(DevicePlatform.Windows);
        var privateWorkspace = device.Attach(TwoSpaceSession(), WorkspaceKind.Private);
        var privateSpace = device.Session(privateWorkspace).Current.Spaces[0].Id;

        var regular = SpaceTab(device, SettingsSpaceTab.Extensions, FirstSpace(device));
        var isolated = device.Query(new SettingsSpaceTabContent(SettingsSpaceTab.Extensions, privateWorkspace,
            privateSpace, OperatingSystemFeature.All));

        Assert.True(Assert.Single(Assert.Single(regular.Sections).Rows).IsEnabled);
        Assert.False(Assert.Single(Assert.Single(isolated.Sections).Rows).IsEnabled);
    }

    [Fact]
    public void TheSeparatePinnedTabsSwitchShowsOnlyInAGroupAndSaysWhatItDoes() {
        using var device = SettingsDevice(DevicePlatform.Windows);
        var primary = FirstSpace(device);
        Assert.DoesNotContain(SpaceTab(device, SettingsSpaceTab.Browsing, primary).Sections,
            section => section.Section == SettingsSection.SpacePinnedTabs);

        var subSpace = AddSubSpace(device, primary);
        var shared = Section(SpaceTab(device, SettingsSpaceTab.Browsing, subSpace), SettingsSection.SpacePinnedTabs);
        var toggle = Assert.IsType<SettingsSwitchControl>(Assert.Single(shared.Rows).Control);
        Assert.False(toggle.IsOn);
        string name = device.Authority.Current.Space(primary)!.Settings.Name;
        Assert.Equal(new SettingsLabelPairText(SettingsLabel.SharedPinnedTabs, name, name), shared.Footer);

        device.Send(Assert.IsType<SettingsImmediateCommit>(toggle.Toggle).Intent);

        var separate = Section(SpaceTab(device, SettingsSpaceTab.Browsing, subSpace), SettingsSection.SpacePinnedTabs);
        Assert.True(Assert.IsType<SettingsSwitchControl>(Assert.Single(separate.Rows).Control).IsOn);
        Assert.Equal(new SettingsLabelNamedText(SettingsLabel.OwnPinnedTabs, new SettingsLiteralText(name)), separate.Footer);
        Assert.True(device.Authority.Current.Space(primary)!.Settings.SeparatesPinnedTabs);
    }

    [Fact]
    public void ThePrivacyPageLeadsToEachSpacesPrivacyWhereSpacesHavePagesOfTheirOwn() {
        using var mac = SettingsDevice(DevicePlatform.Desktop);
        using var windows = SettingsDevice(DevicePlatform.Windows);
        using var phone = SettingsDevice(DevicePlatform.Mobile);

        AssertLayout([
            (SettingsSection.SystemPermissions, [SettingsItem.SystemPermissions]),
            (SettingsSection.SpacesPrivacy, [SettingsItem.SpacePrivacyLinks])
        ], SettingsPage(mac, SettingsDestination.Privacy));
        AssertLayout([(SettingsSection.SpacesPrivacy, [SettingsItem.SpacePrivacyLinks])],
            SettingsPage(windows, SettingsDestination.Privacy));
        AssertLayout([(SettingsSection.ChosenSpacePrivacy, [SettingsItem.ChosenSpacePrivacy])],
            SettingsPage(phone, SettingsDestination.Privacy));
    }

    [Fact]
    public void ThePrivacyPageListsTheWindowsSpacesAndNoOthers() {
        using var device = SettingsDevice(DevicePlatform.Windows);
        device.Attach(TwoSpaceSession(), WorkspaceKind.Private);
        var spaces = device.Authority.Current.Spaces;

        var links = Assert.IsType<SettingsSpaceLinksControl>(Row(SettingsPage(device, SettingsDestination.Privacy),
            SettingsItem.SpacePrivacyLinks).Control).Links;

        Assert.Equal(spaces.Select(space => space.Id), links.Select(link => link.SpaceId));
        Assert.All(links, link => Assert.Equal(SettingsSpaceTab.Privacy, link.Tab));
        Assert.Equal(spaces.Select(space => new SettingsLiteralText(space.Settings.Name)), links.Select(link => link.Name));
    }

    /// Each tab holds the destination it was declared with whichever fixed set
    /// starts first. The generator starts `SettingsDestination` first, whose
    /// Privacy page lists Space tabs, so a page that read a tab while the
    /// destinations were still starting left Extensions holding none and the
    /// palette's Extensions page opened an empty page instead of the tab. The
    /// core is loaded afresh so the destinations start first here too.
    [Fact]
    public void EveryTabHoldsItsDestinationWhenTheDestinationsStartFirst() {
        var context = new AssemblyLoadContext(nameof(EveryTabHoldsItsDestinationWhenTheDestinationsStartFirst), isCollectible: true);
        try {
            var core = context.LoadFromAssemblyPath(typeof(SettingsDestination).Assembly.Location);
            var destinations = core.GetType(typeof(SettingsDestination).FullName!)!;
            var tabs = core.GetType(typeof(SettingsSpaceTab).FullName!)!;
            object Member(Type type, string name) => type.GetField(name, BindingFlags.Public | BindingFlags.Static)!.GetValue(null)!;
            object? Holds(string tab) => tabs.GetProperty(nameof(SettingsSpaceTab.Destination))!.GetValue(Member(tabs, tab));

            Assert.NotEmpty((System.Collections.IEnumerable)destinations.GetProperty(nameof(SettingsDestination.All))!.GetValue(null)!);

            Assert.Same(Member(destinations, nameof(SettingsDestination.Spaces)), Holds(nameof(SettingsSpaceTab.Appearance)));
            Assert.Same(Member(destinations, nameof(SettingsDestination.Extensions)), Holds(nameof(SettingsSpaceTab.Extensions)));
        } finally {
            context.Unload();
        }
    }

    #endregion

    #region Actions - Commits

    [Theory]
    [MemberData(nameof(SpaceTabPlatforms))]
    public void EveryBrowsingMenuOptionChoosesItselfAndLeavesTheOtherRows(string platformName) {
        using var device = SettingsDevice(DevicePlatform.Named(platformName)!);
        var space = FirstSpace(device);
        var menus = SpaceTab(device, SettingsSpaceTab.Browsing, space).Sections.SelectMany(section => section.Rows)
            .Where(row => row.Control is SettingsMenuControl).Select(row => row.Item).ToArray();
        Assert.Equal([SettingsItem.SpaceSearch, SettingsItem.SpaceSearchSuggestions, SettingsItem.CurrentTabCleanup], menus);

        foreach (var item in menus) {
            int count = Menu(device, space, item).Options.Count;
            for (int index = 0; index < count; index++) {
                var others = menus.Where(other => other != item).ToDictionary(other => other, other => Chosen(device, space, other));
                var option = Menu(device, space, item).Options[index];

                device.Send(Assert.IsType<SettingsImmediateCommit>(option.Select).Intent);

                Assert.Equal(option.Title, Menu(device, space, item).Options[Chosen(device, space, item)].Title);
                Assert.All(others, other => Assert.Equal(other.Value, Chosen(device, space, other.Key)));
            }
        }
    }

    [Fact]
    public void ArchiveNowArchivesTheSpacesTabsAndWaitsWhileTheSpaceNeverArchives() {
        using var device = SettingsDevice(DevicePlatform.Windows);
        var space = FirstSpace(device);
        var archive = Row(SpaceTab(device, SettingsSpaceTab.Browsing, space), SettingsItem.ArchiveCurrentTabsNow);
        Assert.True(archive.IsEnabled);
        var press = Assert.IsType<SettingsActionControl>(archive.Control).Action;
        Assert.Equal(new CleanUpCurrentTabs(device.Workspace, space), Assert.IsType<SettingsImmediateCommit>(press).Intent);

        var never = Menu(device, space, SettingsItem.CurrentTabCleanup).Options
            .Single(option => option.Title == new SettingsCurrentTabCleanupText(CurrentTabCleanup.Never));
        device.Send(Assert.IsType<SettingsImmediateCommit>(never.Select).Intent);

        Assert.False(Row(SpaceTab(device, SettingsSpaceTab.Browsing, space), SettingsItem.ArchiveCurrentTabsNow).IsEnabled);
    }

    [Fact]
    public void AShorterRetentionAsksFirstAndALongerOneDoesNot() {
        using var device = SettingsDevice(DevicePlatform.Windows);
        var space = FirstSpace(device);
        Assert.Equal(DataRetention.Forever, Kept(device, space).History);

        var day = RetentionOption(device, space, SettingsItem.KeepsHistory, DataRetention.OneDay);
        var asked = Assert.IsType<SettingsConfirmedCommit>(day.Select);
        Assert.Equal(new SettingsLabelTextPairText(SettingsLabel.RetentionShorteningMessage,
            new SettingsRetainedRecordsText(DataRetentionCategory.History), new SettingsDataRetentionPhraseText(DataRetention.OneDay)),
            asked.Message);
        Assert.Equal(new SettingsLabelNamedText(SettingsLabel.UseRetention, new SettingsDataRetentionText(DataRetention.OneDay)),
            asked.ConfirmTitle);
        Assert.True(asked.IsDestructive);
        Assert.Equal(new SetSpaceRecordRetention(device.Workspace, space, DataRetentionCategory.History, DataRetention.OneDay), asked.Intent);
        // Nothing changes until the person confirms.
        Assert.Equal(DataRetention.Forever, Kept(device, space).History);

        device.Send(asked.Intent);

        var kept = Kept(device, space);
        Assert.Equal(new DataRetentionPreferences(DataRetention.OneDay, DataRetention.Forever, DataRetention.Forever), kept);
        var week = RetentionOption(device, space, SettingsItem.KeepsHistory, DataRetention.OneWeek);
        device.Send(Assert.IsType<SettingsImmediateCommit>(week.Select).Intent);
        Assert.Equal(DataRetention.OneWeek, Kept(device, space).History);
        Assert.IsType<SettingsConfirmedCommit>(RetentionOption(device, space, SettingsItem.KeepsHistory, DataRetention.OneDay).Select);
        Assert.IsType<SettingsConfirmedCommit>(
            RetentionOption(device, space, SettingsItem.KeepsDownloadRecords, DataRetention.OneYear).Select);
    }

    [Fact]
    public void AskingAboutASpaceTheWorkspaceDoesNotHoldIsRefused() {
        using var device = SettingsDevice(DevicePlatform.Windows);

        var refused = Assert.Throws<Rejected>(() =>
            device.Query(new SettingsSpaceTabContent(SettingsSpaceTab.Browsing, device.Workspace, Guid.NewGuid(), OperatingSystemFeature.All)));

        Assert.IsType<UnknownSpace>(refused.Rejection);
    }

    [Fact]
    public void ResetAllShowsOnlyWithSavedChoicesAndAsksBeforeForgettingThem() {
        using var device = SettingsDevice(DevicePlatform.Windows);
        var space = FirstSpace(device);
        Assert.DoesNotContain(Section(SpaceTab(device, SettingsSpaceTab.Privacy, space), SettingsSection.SitePermissions).Rows,
            row => row.Item == SettingsItem.ResetSitePermissions);
        device.Send(new DecideSitePermission(space, new SiteOrigin("https", "news.example", 443), SitePermission.Camera, null,
            SitePermissionDecision.DenyPersistently));

        var reset = Assert.IsType<SettingsActionControl>(Row(SpaceTab(device, SettingsSpaceTab.Privacy, space),
            SettingsItem.ResetSitePermissions).Control);
        var asked = Assert.IsType<SettingsConfirmedCommit>(reset.Action);
        Assert.True(reset.IsDestructive);
        Assert.Equal(new SettingsLabelText(SettingsLabel.ResetPermissionsMessage), asked.Message);
        Assert.Equal(new ResetSpacePermissions(space), asked.Intent);
        device.Send(asked.Intent);

        Assert.DoesNotContain(Section(SpaceTab(device, SettingsSpaceTab.Privacy, space), SettingsSection.SitePermissions).Rows,
            row => row.Item == SettingsItem.ResetSitePermissions);
    }

    [Fact]
    public void AGroupsSpaceSaysItSharesItsPrivacyAndWhatClearingReachesInTheOthers() {
        using var device = SettingsDevice(DevicePlatform.Windows);
        var primary = FirstSpace(device);
        Assert.DoesNotContain(SpaceTab(device, SettingsSpaceTab.Privacy, primary).Sections,
            section => section.Section == SettingsSection.SpaceGroupSharing);
        Assert.Equal(new SettingsLabelText(SettingsLabel.SignedOutOfSpace),
            device.Query(new WebsiteDataRemoval(device.Workspace, primary, Guid.NewGuid())).Message);

        var subSpace = AddSubSpace(device, primary);

        string name = device.Authority.Current.Space(primary)!.Settings.Name;
        Assert.Equal(new SettingsLabelNamedText(SettingsLabel.SharedBySubSpaces, new SettingsLiteralText(name)),
            Section(SpaceTab(device, SettingsSpaceTab.Privacy, subSpace), SettingsSection.SpaceGroupSharing).Footer);
        Assert.Equal(new SettingsLabelText(SettingsLabel.SignedOutOfGroup),
            device.Query(new WebsiteDataRemoval(device.Workspace, subSpace, Guid.NewGuid())).Message);
    }

    [Fact]
    public void RemoveAllAsksAboutTheSpaceAndDeletesEverySitesDataUnderThePlatformsRequest() {
        using var device = SettingsDevice(DevicePlatform.Windows);
        var space = device.Authority.Current.Spaces[0];
        var request = Guid.NewGuid();

        var asked = device.Query(new WebsiteDataRemoval(device.Workspace, space.Id, request));

        Assert.Equal(new SettingsLabelNamedText(SettingsLabel.RemoveAllWebsiteDataQuestion, new SettingsLiteralText(space.Settings.Name)),
            asked.Title);
        Assert.True(asked.IsDestructive);
        var deletion = Assert.IsType<DeleteBrowsingData>(asked.Intent);
        Assert.Equal((request, space.ProfileId, BrowsingDataRange.AllTime), (deletion.RequestId, deletion.ProfileId, deletion.Range));
        Assert.Equal(BrowsingDataCategory.All.Where(category => category.ClearsBySite), deletion.Categories);
    }

    [Fact]
    public void ClearAsksWithTheChosenRangeAndCategoriesAndClearsTheSpacesHistoryWithTheEngines() {
        using var device = SettingsDevice(DevicePlatform.Windows);
        var space = FirstSpace(device);
        var request = Guid.NewGuid();
        Assert.IsType<NoBrowsingDataCategory>(Assert.Throws<Rejected>(() => device.Query(
            new BrowsingDataClearing(device.Workspace, space, request, BrowsingDataRange.AllTime, []))).Rejection);

        var asked = device.Query(new BrowsingDataClearing(device.Workspace, space, request, BrowsingDataRange.AllTime,
            [BrowsingDataCategory.Cache, BrowsingDataCategory.History]));

        var message = Assert.IsType<SettingsLabelTextPairText>(asked.Message);
        Assert.Equal((SettingsLabel.ClearBrowsingDataMessage, new SettingsBrowsingDataRangeText(BrowsingDataRange.AllTime)),
            (message.Label, message.First));
        var categories = Assert.IsType<SettingsJoinedText>(message.Second);
        Assert.Equal(TextJoinStyle.Conjunction, categories.Style);
        Assert.Equal([new SettingsBrowsingDataCategoryText(BrowsingDataCategory.History), new SettingsBrowsingDataCategoryText(BrowsingDataCategory.Cache)],
            categories.Parts);
        var clearing = Assert.IsType<ClearSpaceBrowsingData>(asked.Intent);
        Assert.Equal(request, clearing.RequestId);
        Assert.NotEmpty(device.Authority.Current.Space(space)!.History);

        device.Send(clearing);

        Assert.Empty(device.Authority.Current.Space(space)!.History);
    }

    #endregion

    #region Actions - Refreshes

    /// Each change a Space's tab declares it is refreshed by comes from
    /// something that changes what the tab shows.
    [Fact]
    public void EveryChangeASpacesTabDeclaresChangesWhatItShows() {
        using var device = SettingsDevice(DevicePlatform.Desktop);
        var primary = FirstSpace(device);
        var declared = typeof(SettingsSpaceTabContent).GetCustomAttribute<RefreshedByAttribute>()!.Changes;
        List<Type> proven = [];
        void Proves<TChange>(Guid space, SettingsSpaceTab tab, Intent intent) where TChange : Change {
            var before = SpaceTab(device, tab, space);
            var changes = device.Send(intent);
            Assert.Contains(changes, change => change is TChange);
            Assert.Contains(typeof(TChange), declared);
            Assert.NotEqual(Layout(before), Layout(SpaceTab(device, tab, space)));
            proven.Add(typeof(TChange));
        }

        Proves<SpaceSettingsChanged>(primary, SettingsSpaceTab.Privacy,
            new SetSpaceRecordRetention(device.Workspace, primary, DataRetentionCategory.Archive, DataRetention.OneYear));
        var other = SearchProviderOtherThan(device, device.Query(new SettingsPageContent(SettingsDestination.Search, device.Workspace,
            OperatingSystemFeature.All)));
        Proves<SearchCatalogChanged>(primary, SettingsSpaceTab.Browsing, new ChooseDefaultSearch(other));
        Proves<SitePermissionsChanged>(primary, SettingsSpaceTab.Privacy, new DecideSitePermission(primary,
            new SiteOrigin("https", "news.example", 443), SitePermission.Camera, null, SitePermissionDecision.DenyPersistently));
        Proves<DownloadPreferencesChanged>(primary, SettingsSpaceTab.Browsing,
            new SetSpaceDownloads(new SpaceDownloadPreferences(primary, AsksWhereToSave: true, Folder: null)));
        var window = device.Open(primary);
        var subSpace = Guid.NewGuid();
        Proves<SpacesChanged>(primary, SettingsSpaceTab.Browsing, new AddSubSpace(device.Workspace, window, subSpace, primary));
        Proves<WorkspaceChanged>(primary, SettingsSpaceTab.Browsing,
            new BeginDeletingSpace(device.Workspace, window, subSpace, Guid.NewGuid()));

        Assert.Equal(declared.Order(TypeNames.Instance), proven.Order(TypeNames.Instance));
    }

    #endregion

    #region Actions - Fixtures

    /// The platforms whose Settings give each Space a page of tabs.
    public static TheoryData<string> SpaceTabPlatforms => new(DevicePlatform.Desktop.Name, DevicePlatform.Windows.Name);

    /// Orders types by name, so two lists of change types compare whatever
    /// order they were declared or proven in.
    private sealed class TypeNames : IComparer<Type> {
        public static readonly TypeNames Instance = new();

        public int Compare(Type? x, Type? y) => string.CompareOrdinal(x?.Name, y?.Name);
    }

    /// The first Space of the device's session.
    private static Guid FirstSpace(TestDevice device) => device.Authority.Current.Spaces[0].Id;

    /// `tab` of `space`'s page on a system that offers every operating-system feature.
    private static SettingsPageContentAnswer SpaceTab(TestDevice device, SettingsSpaceTab tab, Guid space) =>
        device.Query(new SettingsSpaceTabContent(tab, device.Workspace, space, OperatingSystemFeature.All));

    /// Starts a Sub-Space after `primary`, in its group, and answers it.
    private static Guid AddSubSpace(TestDevice device, Guid primary) {
        var subSpace = Guid.NewGuid();
        device.Send(new AddSubSpace(device.Workspace, device.Open(primary), subSpace, primary));
        return subSpace;
    }

    private static SettingsMenuControl Menu(TestDevice device, Guid space, SettingsItem item) =>
        Assert.IsType<SettingsMenuControl>(Row(SpaceTab(device, SettingsSpaceTab.Browsing, space), item).Control);

    /// The index of the option `item`'s menu has chosen.
    private static int Chosen(TestDevice device, Guid space, SettingsItem item) =>
        Menu(device, space, item).Options.ToList().FindIndex(option => option.IsSelected);

    private static DataRetentionPreferences Kept(TestDevice device, Guid space) =>
        device.Authority.Current.Space(space)!.Settings.BrowsingPreferences.DataRetention;

    private static SettingsOption RetentionOption(TestDevice device, Guid space, SettingsItem item, DataRetention retention) =>
        Assert.IsType<SettingsMenuControl>(Row(SpaceTab(device, SettingsSpaceTab.Privacy, space), item).Control).Options
            .Single(option => option.Title == new SettingsDataRetentionText(retention));

    /// A provider the Search page's default menu offers that is not chosen now.
    private static string SearchProviderOtherThan(TestDevice device, SettingsPageContentAnswer search) {
        var options = Assert.IsType<SettingsMenuControl>(Row(search, SettingsItem.DefaultSearch).Control).Options;
        var choose = Assert.IsType<SettingsImmediateCommit>(options.First(option => !option.IsSelected).Select);
        return Assert.IsType<ChooseDefaultSearch>(choose.Intent).ProviderName;
    }

    /// Everything a page shows, as the bytes the platform receives.
    private static byte[] Layout(SettingsPageContentAnswer page) {
        var writer = new WireWriter();
        ContractCodec.WriteSettingsPageContentAnswer(writer, page);
        return writer.WrittenSpan.ToArray();
    }

    #endregion
}

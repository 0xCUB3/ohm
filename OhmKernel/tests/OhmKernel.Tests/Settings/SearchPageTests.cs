using OhmKernel.Contracts;

using Xunit;

namespace OhmKernel.Tests;

/// The Search page the core describes: which groups and rows each platform
/// offers in order, the layout's segmented choice, that every row's commit
/// changes its own value and no other, the order of the palette's sections,
/// and the question asked before the palette forgets what it learned.
public sealed partial class BrowserContractsTests {
    #region Actions - Search Rows Each Platform Offers

    [Fact]
    public void MacSearchPageOffersTheMacsRowsInOrder() {
        using var device = SettingsDevice(DevicePlatform.Desktop);

        var search = SettingsPage(device, SettingsDestination.Search);
        AssertLayout([
            (SettingsSection.Search, [
                SettingsItem.DefaultSearch, SettingsItem.PrivateSearch, SettingsItem.SearchSuggestions, SettingsItem.TabToSearchProviders,
                SettingsItem.SpaceToSearchProviders
            ]),
            (SettingsSection.Results, [
                SettingsItem.ResultsLayout, SettingsItem.ShowsTopHit, SettingsItem.PrefersOpenTabs, SettingsItem.ShowsMatchReasons
            ]),
            (SettingsSection.PaletteSections, [SettingsItem.PaletteSections, SettingsItem.ResetPaletteSectionOrder]),
            (SettingsSection.AlsoShow, [
                SettingsItem.ShowsSettingsPages, SettingsItem.ShowsScopeFilters, SettingsItem.ShowsCalculator, SettingsItem.ShowsPasteAndGo
            ]),
            (SettingsSection.Typing, [
                SettingsItem.PrefersSitesOverSearch, SettingsItem.CompletesInline, SettingsItem.LearnsChoices, SettingsItem.ClearLearnedChoices
            ]),
            (SettingsSection.SearchProviders, [SettingsItem.SearchProviders])
        ], search);
        Assert.Equal(new SettingsFootnoteText(SettingsFootnote.DefaultSearchPerDevice), Section(search, SettingsSection.Search).Footer);
        Assert.Equal(new SettingsFootnoteText(SettingsFootnote.DragsPaletteSections), Section(search, SettingsSection.PaletteSections).Footer);
        Assert.Equal(new SettingsFootnoteText(SettingsFootnote.LearnedChoicesStay), Section(search, SettingsSection.Typing).Footer);
        Assert.Null(Section(search, SettingsSection.SearchProviders).Title);
    }

    [Fact]
    public void IPhoneAndIPadSearchPageOffersTheirRowsInOrder() {
        using var device = SettingsDevice(DevicePlatform.Mobile);

        var search = SettingsPage(device, SettingsDestination.Search);
        AssertLayout([
            (SettingsSection.Search, [
                SettingsItem.DefaultSearch, SettingsItem.PrivateSearch, SettingsItem.SearchSuggestions, SettingsItem.TabToSearchProviders,
                SettingsItem.SpaceToSearchProviders
            ]),
            (SettingsSection.Results, [
                SettingsItem.ResultsLayout, SettingsItem.ShowsTopHit, SettingsItem.PrefersOpenTabs, SettingsItem.ShowsMatchReasons
            ]),
            (SettingsSection.PaletteSections, [SettingsItem.PaletteSections, SettingsItem.ResetPaletteSectionOrder]),
            (SettingsSection.AlsoShow, [SettingsItem.ShowsSettingsPages, SettingsItem.ShowsScopeFilters, SettingsItem.ShowsCalculator]),
            (SettingsSection.Typing, [
                SettingsItem.PrefersSitesOverSearch, SettingsItem.CompletesInline, SettingsItem.LearnsChoices, SettingsItem.ClearLearnedChoices
            ]),
            (SettingsSection.SearchProviders, [SettingsItem.SearchProviders])
        ], search);
        Assert.Equal(new SettingsFootnoteText(SettingsFootnote.DragsPaletteSections), Section(search, SettingsSection.PaletteSections).Footer);
    }

    [Fact]
    public void WindowsSearchPageOffersOnlyTheRowsItsInterfaceHasBuilt() {
        using var device = SettingsDevice(DevicePlatform.Windows);

        var search = SettingsPage(device, SettingsDestination.Search);
        AssertLayout([
            (SettingsSection.Search, [
                SettingsItem.DefaultSearch, SettingsItem.PrivateSearch, SettingsItem.SearchSuggestions, SettingsItem.TabToSearchProviders,
                SettingsItem.SpaceToSearchProviders
            ]),
            (SettingsSection.Results, [
                SettingsItem.ResultsLayout, SettingsItem.ShowsTopHit, SettingsItem.PrefersOpenTabs, SettingsItem.ShowsMatchReasons
            ]),
            (SettingsSection.PaletteSections, [SettingsItem.PaletteSections, SettingsItem.ResetPaletteSectionOrder]),
            (SettingsSection.AlsoShow, [
                SettingsItem.ShowsSettingsPages, SettingsItem.ShowsScopeFilters, SettingsItem.ShowsCalculator, SettingsItem.ShowsPasteAndGo
            ]),
            (SettingsSection.Typing, [
                SettingsItem.PrefersSitesOverSearch, SettingsItem.CompletesInline, SettingsItem.LearnsChoices, SettingsItem.ClearLearnedChoices
            ]),
            (SettingsSection.SearchProviders, [SettingsItem.SearchProviders])
        ], search);
        Assert.Equal(new SettingsFootnoteText(SettingsFootnote.MovesPaletteSectionsWithArrows),
            Section(search, SettingsSection.PaletteSections).Footer);
    }

    #endregion

    #region Actions - Search Controls

    [Fact]
    public void TheLayoutIsASegmentedChoiceOfThePalettesLayoutsWithTheChosenOneSelected() {
        using var device = SettingsDevice(DevicePlatform.Windows);

        var layout = Assert.IsType<SettingsSegmentedControl>(Row(SettingsPage(device, SettingsDestination.Search), SettingsItem.ResultsLayout).Control);

        Assert.Equal([.. PaletteLayout.All.Select(choice => (SettingsText)new SettingsPaletteLayoutText(choice))],
            layout.Options.Select(option => option.Title));
        Assert.Equal([true, false], layout.Options.Select(option => option.IsSelected));
        Assert.All(layout.Options, option => Assert.Null(option.Icon));
    }

    [Fact]
    public void TheSpaceTriggersLineSaysWhatAPersonTypesForTheChoiceMadeNow() {
        using var device = SettingsDevice(DevicePlatform.Windows);
        var row = Row(SettingsPage(device, SettingsDestination.Search), SettingsItem.SpaceToSearchProviders);
        Assert.Equal(new SettingsProviderSpaceTriggerExampleText(SearchProviderSpaceTrigger.PrefixedShortcut), row.Subtitle);

        var offTitle = new SettingsProviderSpaceTriggerText(SearchProviderSpaceTrigger.Off);
        var off = Assert.Single(Assert.IsType<SettingsMenuControl>(row.Control).Options, option => option.Title == offTitle);
        device.Send(Assert.IsType<SettingsImmediateCommit>(off.Select).Intent);

        Assert.Equal(new SettingsProviderSpaceTriggerExampleText(SearchProviderSpaceTrigger.Off),
            Row(SettingsPage(device, SettingsDestination.Search), SettingsItem.SpaceToSearchProviders).Subtitle);
    }

    [Theory]
    [MemberData(nameof(SettingsPlatforms))]
    public void EveryCommitOnTheSearchPageChangesItsOwnRowAndNoOther(string platformName) {
        using var device = SettingsDevice(DevicePlatform.Named(platformName)!);
        var rows = SearchRows(device).Where(row => SearchChoices(row.Control) is not null);
        foreach (var row in rows) {
            // A switch is turned the other way, and each option of a choice is
            // chosen in turn, from the page as it stands each time.
            int commits = SearchChoices(row.Control)!.Count;
            for (int index = 0; index < commits; index++) {
                var before = SearchRowValues(device);
                var current = SearchChoices(Assert.Single(SearchRows(device), candidate => candidate.Item == row.Item).Control)!;
                device.Send(Assert.IsType<SettingsImmediateCommit>(current[index].Commit).Intent);

                var after = SearchRowValues(device);
                Assert.Equal(current[index].Shows, after[row.Item]);
                Assert.All(before.Keys.Where(item => item != row.Item), item => Assert.Equal(before[item], after[item]));
            }
        }
    }

    #endregion

    #region Actions - Palette Sections

    [Fact]
    public void ThePalettesSectionsMoveAndLimitOneKindAndResetOrderPutsTheDefaultOrderBack() {
        using var device = SettingsDevice(DevicePlatform.Windows);
        Assert.False(Row(SettingsPage(device, SettingsDestination.Search), SettingsItem.ResetPaletteSectionOrder).IsEnabled);

        device.Send(new MovePaletteSection(device.Workspace, PaletteSource.History, Index: 0));
        device.Send(new LimitPaletteSource(device.Workspace, PaletteSource.History, Limit: 15));

        var moved = Palette(device);
        Assert.Equal(PaletteSource.History, moved.Sections[0].Source);
        Assert.Equal(15, moved.Limit(PaletteSource.History));
        Assert.All(PaletteSource.All.Where(source => source != PaletteSource.History),
            source => Assert.Equal(source.DefaultLimit, moved.Limit(source)));
        var reset = Row(SettingsPage(device, SettingsDestination.Search), SettingsItem.ResetPaletteSectionOrder);
        Assert.True(reset.IsEnabled);

        device.Send(Assert.IsType<SettingsImmediateCommit>(Assert.IsType<SettingsActionControl>(reset.Control).Action).Intent);

        var restored = Palette(device);
        Assert.Equal(PalettePreferences.Default.Sections.Select(choice => choice.Source), restored.Sections.Select(choice => choice.Source));
        Assert.Equal(15, restored.Limit(PaletteSource.History));
        Assert.False(Row(SettingsPage(device, SettingsDestination.Search), SettingsItem.ResetPaletteSectionOrder).IsEnabled);
    }

    #endregion

    #region Actions - Learned Choices

    [Fact]
    public void ClearingLearnedChoicesAsksFirstInTheMacsWordsAndThenForgetsThem() {
        using var device = SettingsDevice(DevicePlatform.Windows);
        var clear = Assert.IsType<SettingsActionControl>(
            Row(SettingsPage(device, SettingsDestination.Search), SettingsItem.ClearLearnedChoices).Control);
        Assert.Equal(new SettingsItemTitleText(SettingsItem.ClearLearnedChoices), clear.Title);
        Assert.True(clear.IsDestructive);

        var question = Assert.IsType<SettingsConfirmedCommit>(clear.Action);

        Assert.Equal(
            (new SettingsLabelText(SettingsLabel.ClearLearnedChoicesQuestion), new SettingsLabelText(SettingsLabel.ClearLearnedChoicesMessage),
                new SettingsLabelText(SettingsLabel.ClearLearnedChoices), true),
            ((SettingsText)question.Title, (SettingsText)question.Message, (SettingsText)question.ConfirmTitle, question.IsDestructive));
        Assert.Equal(
            ("Clear what the palette learned?", "The palette forgets which results you chose for what you typed.", "Clear Learned Choices"),
            (SettingsLabel.ClearLearnedChoicesQuestion.Text, SettingsLabel.ClearLearnedChoicesMessage.Text, SettingsLabel.ClearLearnedChoices.Text));
        Assert.Equal(new ClearPaletteChoices(), question.Intent);
    }

    #endregion

    #region Actions - Search Fixtures

    private static PalettePreferences Palette(TestDevice device) => device.Authority.Preferences(device.Authority.Current).Palette;

    private static IEnumerable<SettingsRow> SearchRows(TestDevice device) =>
        SettingsPage(device, SettingsDestination.Search).Sections.SelectMany(section => section.Rows);

    /// The value every row with a choice shows now: a switch on or off, or the
    /// title of the option chosen.
    private static Dictionary<SettingsItem, string> SearchRowValues(TestDevice device) =>
        SearchRows(device).Where(row => SearchChoices(row.Control) is not null)
            .ToDictionary(row => row.Item, row => SearchValue(row.Control));

    private static string SearchValue(SettingsControl control) => control switch {
        SettingsSwitchControl toggle => toggle.IsOn.ToString(),
        SettingsMenuControl menu => menu.Options.Single(option => option.IsSelected).Title.ToString(),
        SettingsSegmentedControl segmented => segmented.Options.Single(option => option.IsSelected).Title.ToString(),
        _ => throw new ArgumentOutOfRangeException(nameof(control))
    };

    /// What each change of a row with a choice commits and the value the row
    /// shows after it, or null for a row with no choice.
    private static IReadOnlyList<(SettingsCommit Commit, string Shows)>? SearchChoices(SettingsControl control) => control switch {
        SettingsSwitchControl toggle => [(toggle.Toggle, (!toggle.IsOn).ToString())],
        SettingsMenuControl menu => [.. menu.Options.Select(option => (option.Select, option.Title.ToString()))],
        SettingsSegmentedControl segmented => [.. segmented.Options.Select(option => (option.Select, option.Title.ToString()))],
        _ => null
    };

    #endregion
}

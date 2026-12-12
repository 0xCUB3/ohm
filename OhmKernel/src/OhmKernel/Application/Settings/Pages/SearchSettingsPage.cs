using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// Search settings, as the Mac's `BrowserSearchSettingsPane` shows them: the
/// default search and the one private windows follow, suggestions and how
/// Tab and Space reach a provider; how the command palette arranges and ranks
/// its results, its sections, the kinds that join them, and how it treats
/// typing and what it learned; then every search provider, the longest list,
/// last.
internal sealed class SearchSettingsPage() : SettingsPageDescription(Sections) {
    #region Static Variables

    /// Whether the palette's sections stand in an order of the person's own.
    private static readonly Func<SettingsPageContext, bool> SectionsReordered = context =>
        !context.Preferences.Palette.Sections.Select(choice => choice.Source)
            .SequenceEqual(PalettePreferences.Default.Sections.Select(choice => choice.Source));

    private static readonly IReadOnlyList<SettingsSectionDescription> Sections = [
        new(SettingsSection.Search, [
            new MenuChoiceRowDescription<SearchProvider>(SettingsItem.DefaultSearch,
                options: context => [.. context.Search.DefaultChoices],
                isSelected: (context, provider) => provider.Name == context.Search.Default.Name,
                title: provider => new SettingsLiteralText(provider.Title),
                choosing: (_, provider) => new ChooseDefaultSearch(provider.Name)),
            new MenuChoiceRowDescription<SearchProvider>(SettingsItem.PrivateSearch,
                options: context => [.. context.Search.DefaultChoices],
                isSelected: (context, provider) => provider.Name == context.Search.PrivateDefault.Name,
                title: provider => new SettingsLiteralText(provider.Title),
                choosing: (_, provider) => new ChoosePrivateSearch(provider.Name)),
            new SwitchRowDescription(SettingsItem.SearchSuggestions,
                isOn: context => context.Search.SuggestionsEnabled,
                setting: (_, on) => new SetSearchSuggestions(on)),
            new SwitchRowDescription(SettingsItem.TabToSearchProviders, AppPreferenceSwitch.SearchesSitesWithTab),
            new MenuChoiceRowDescription<SearchProviderSpaceTrigger>(SettingsItem.SpaceToSearchProviders,
                options: _ => SearchProviderSpaceTrigger.All,
                isSelected: (context, trigger) => context.Preferences.Palette.ProviderSpaceTrigger == trigger,
                title: trigger => new SettingsProviderSpaceTriggerText(trigger),
                choosing: (context, trigger) => new ChooseProviderSpaceTrigger(context.PreferencesWorkspaceId, trigger),
                subtitle: context => new SettingsProviderSpaceTriggerExampleText(context.Preferences.Palette.ProviderSpaceTrigger))
        ], footnotes: [SettingsFootnote.DefaultSearchPerDevice]),
        new(SettingsSection.Results, [
            new SegmentedChoiceRowDescription<PaletteLayout>(SettingsItem.ResultsLayout,
                options: _ => PaletteLayout.All,
                isSelected: (context, layout) => context.Preferences.Palette.Layout == layout,
                title: layout => new SettingsPaletteLayoutText(layout),
                choosing: (context, layout) => new ChoosePaletteLayout(context.PreferencesWorkspaceId, layout)),
            new SwitchRowDescription(SettingsItem.ShowsTopHit, AppPreferenceSwitch.ShowsPaletteTopHit),
            new SwitchRowDescription(SettingsItem.PrefersOpenTabs, AppPreferenceSwitch.PrefersOpenTabs),
            new SwitchRowDescription(SettingsItem.ShowsMatchReasons, AppPreferenceSwitch.ShowsPaletteReasons)
        ]),
        new(SettingsSection.PaletteSections, [
            new SurfaceRowDescription(SettingsItem.PaletteSections, SettingsSurface.PaletteSections),
            new ActionRowDescription(SettingsItem.ResetPaletteSectionOrder,
                context => new SettingsImmediateCommit(new RestorePaletteSectionOrder(context.PreferencesWorkspaceId)),
                enabled: SectionsReordered)
        ], footnotes: [SettingsFootnote.DragsPaletteSections, SettingsFootnote.MovesPaletteSectionsWithArrows]),
        new(SettingsSection.AlsoShow, [
            Offering(SettingsItem.ShowsSettingsPages, PaletteSource.SettingsPages),
            Offering(SettingsItem.ShowsScopeFilters, PaletteSource.Scopes),
            Offering(SettingsItem.ShowsCalculator, PaletteSource.Calculator),
            Offering(SettingsItem.ShowsPasteAndGo, PaletteSource.PasteAndGo, offered: context => context.Platform.Palette.SupportsPasteAndGo)
        ]),
        new(SettingsSection.Typing, [
            new SwitchRowDescription(SettingsItem.PrefersSitesOverSearch, AppPreferenceSwitch.PrefersSitesOverSearch),
            new SwitchRowDescription(SettingsItem.CompletesInline, AppPreferenceSwitch.CompletesInline),
            new SwitchRowDescription(SettingsItem.LearnsChoices, AppPreferenceSwitch.LearnsPaletteChoices),
            new ActionRowDescription(SettingsItem.ClearLearnedChoices, _ => new SettingsConfirmedCommit(
                    new SettingsLabelText(SettingsLabel.ClearLearnedChoicesQuestion),
                    new SettingsLabelText(SettingsLabel.ClearLearnedChoicesMessage),
                    new SettingsLabelText(SettingsLabel.ClearLearnedChoices), IsDestructive: true, new ClearPaletteChoices()),
                isDestructive: true)
        ], footnotes: [SettingsFootnote.LearnedChoicesStay]),
        new(SettingsSection.SearchProviders, [new SurfaceRowDescription(SettingsItem.SearchProviders, SettingsSurface.SearchProviders)],
            offered: context => context.Platform.SupportsEditingSearchProviders)
    ];

    #endregion

    #region Actions - Rows

    /// The switch that has the palette offer results of `source` or not.
    private static SwitchRowDescription Offering(SettingsItem item, PaletteSource source,
        Func<SettingsPageContext, bool>? offered = null) =>
        new(item, isOn: context => context.Preferences.Palette.Offers(source),
            setting: (context, on) => new SetPaletteSourceOffered(context.PreferencesWorkspaceId, source, on), offered: offered);

    #endregion
}

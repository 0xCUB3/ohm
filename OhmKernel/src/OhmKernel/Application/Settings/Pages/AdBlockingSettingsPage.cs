using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// Ad Blocking settings, as the Mac's `BrowserAdBlockingSettingsPane` shows
/// them: the blocking level (with its summary beneath, and, while a list was
/// turned against the level, "Customized" beside it and its reset, which
/// chooses the level in force again), the built-in filter lists by group,
/// when they were last updated with Update Now, the person's own lists, their
/// own filters, and the sites with blocking off. Every row below the level
/// waits while blocking is off.
internal sealed class AdBlockingSettingsPage() : SettingsPageDescription(Sections) {
    #region Static Variables

    /// Whether blocking is on at all; every row below the level waits while off.
    private static readonly Func<SettingsPageContext, bool> BlocksContent = context =>
        context.FilterLists.Level.BlocksContent;

    private static readonly IReadOnlyList<SettingsSectionDescription> Sections = [
        new(SettingsSection.ContentBlockingLevel, [
            new SegmentedChoiceRowDescription<ContentBlockingLevel>(SettingsItem.ContentBlockingLevel,
                options: _ => ContentBlockingLevel.All,
                isSelected: (context, level) => context.FilterLists.Level == level,
                title: level => new SettingsContentBlockingLevelText(level),
                choosing: (_, level) => new SetContentBlockingLevel(level)) {
                Note = context => context.FilterLists.IsCustomized ? new SettingsLabelText(SettingsLabel.Customized) : null,
                Reset = new SettingsRowReset(isDefault: context => !context.FilterLists.IsCustomized,
                    restoring: context => new SetContentBlockingLevel(context.FilterLists.Level))
            }
        ], footer: context => new SettingsContentBlockingLevelSummaryText(context.FilterLists.Level)),
        new(SettingsSection.AdsAndTrackers, [
            new SurfaceRowDescription(SettingsItem.AdsAndTrackersFilterLists, SettingsSurface.AdsAndTrackersFilterLists,
                enabled: BlocksContent)
        ]),
        new(SettingsSection.RegionalFilterLists, [
            new SurfaceRowDescription(SettingsItem.RegionalFilterLists, SettingsSurface.RegionalFilterLists,
                enabled: BlocksContent)
        ]),
        new(SettingsSection.AnnoyancesFilterLists, [
            new SurfaceRowDescription(SettingsItem.AnnoyancesFilterLists, SettingsSurface.AnnoyancesFilterLists,
                enabled: BlocksContent)
        ]),
        new(SettingsSection.FilterListUpdates, [
            new SurfaceRowDescription(SettingsItem.FilterListUpdates, SettingsSurface.FilterListUpdates,
                enabled: BlocksContent)
        ]),
        new(SettingsSection.CustomFilterLists, [
            new SurfaceRowDescription(SettingsItem.CustomFilterLists, SettingsSurface.CustomFilterLists,
                enabled: BlocksContent)
        ], footnotes: [SettingsFootnote.CustomFilterListsSubscribe]),
        new(SettingsSection.CustomFilters, [
            new SurfaceRowDescription(SettingsItem.CustomFilters, SettingsSurface.CustomFilters,
                enabled: BlocksContent)
        ], footnotes: [SettingsFootnote.CustomFiltersWithBlockElement, SettingsFootnote.CustomFiltersPlain]),
        new(SettingsSection.BlockingSites, [
            new SurfaceRowDescription(SettingsItem.BlockingSites, SettingsSurface.BlockingSites,
                enabled: BlocksContent)
        ], footnotes: [SettingsFootnote.BlockingSitesFromPageMenu, SettingsFootnote.BlockingSitesFromSiteControls])
    ];

    #endregion
}

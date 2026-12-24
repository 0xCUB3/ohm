using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// Ad Blocking settings: whether Ohm blocks, with "Customized" beside it and
/// its reset while a built-in list differs from what it starts as, a switch
/// for each kind of thing it blocks, the built-in lists by group, how often
/// they update and when they last did with Update Now, the person's own lists,
/// their own filters, and the sites with blocking off. Every row below the
/// first waits while blocking is off.
internal sealed class AdBlockingSettingsPage() : SettingsPageDescription(Sections) {
    #region Static Variables

    /// Whether blocking is on at all; every row below the level waits while off.
    private static readonly Func<SettingsPageContext, bool> BlocksContent = context =>
        context.FilterLists.IsOn;

    private static readonly IReadOnlyList<SettingsSectionDescription> Sections = [
        new(SettingsSection.ContentBlocking, [
            new SwitchRowDescription(SettingsItem.ContentBlocking, isOn: BlocksContent,
                setting: (_, on) => new SetContentBlocking(on)) {
                Note = context => context.FilterLists.IsCustomized ? new SettingsLabelText(SettingsLabel.Customized) : null,
                Reset = new SettingsRowReset(isDefault: context => !context.FilterLists.IsCustomized,
                    restoring: _ => new ResetFilterLists())
            },
            new SurfaceRowDescription(SettingsItem.FilterKinds, SettingsSurface.FilterKinds, enabled: BlocksContent)
        ]),
        new(SettingsSection.FilterLists, [
            new SurfaceRowDescription(SettingsItem.FilterLists, SettingsSurface.FilterLists, enabled: BlocksContent)
        ]),
        new(SettingsSection.FilterListUpdates, [
            new MenuChoiceRowDescription<FilterUpdateSchedule>(SettingsItem.FilterSchedule,
                options: _ => FilterUpdateSchedule.All,
                isSelected: (context, schedule) => context.FilterLists.Schedule == schedule,
                title: schedule => new SettingsFilterUpdateScheduleText(schedule),
                choosing: (_, schedule) => new SetFilterSchedule(schedule), enabled: BlocksContent),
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

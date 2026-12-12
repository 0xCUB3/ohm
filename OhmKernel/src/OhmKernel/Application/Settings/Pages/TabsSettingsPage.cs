using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// Tabs settings, as the Mac's `BrowserTabsSettingsPane` shows them: how new
/// tabs open, what closing a pinned or saved tab does, Split View focus,
/// switching between recent tabs, Tidy, and the sidebar's widgets.
internal sealed class TabsSettingsPage() : SettingsPageDescription(Sections) {
    #region Static Variables

    private static readonly IReadOnlyList<SettingsSectionDescription> Sections = [
        new(SettingsSection.NewTabs, [
            new SwitchRowDescription(SettingsItem.FocusesNewTabs, LinkBehavior.FocusesNewTabs),
            new SwitchRowDescription(SettingsItem.FollowsMovedTabs, LinkBehavior.FollowsMovedTabs),
            new MenuChoiceRowDescription<NewTabPosition>(SettingsItem.NewTabPosition,
                options: _ => NewTabPosition.All,
                isSelected: (context, position) => context.Preferences.NewTabPosition == position,
                title: position => new SettingsNewTabPositionText(position),
                choosing: (context, position) => new ChooseNewTabPosition(context.PreferencesWorkspaceId, position)),
            new SwitchRowDescription(SettingsItem.NewTabsJoinFolder, AppPreferenceSwitch.NewTabsJoinFolder)
        ]),
        new(SettingsSection.PinnedAndSavedTabs, [
            new MenuChoiceRowDescription<SavedTabClosePolicy>(SettingsItem.PinnedTabClose,
                options: _ => SavedTabClosePolicy.All,
                isSelected: (context, policy) => context.Preferences.PinnedTabClose == policy,
                title: policy => new SettingsClosePolicyText(policy),
                choosing: (context, policy) => new ChoosePinnedTabClose(context.PreferencesWorkspaceId, policy),
                offered: context => context.Platform.Tabs.SupportsSeparatePinnedTabClose),
            new MenuChoiceRowDescription<SavedTabClosePolicy>(SettingsItem.SavedTabClose,
                options: _ => SavedTabClosePolicy.All,
                isSelected: (context, policy) => context.Preferences.SavedTabClose == policy,
                title: policy => new SettingsClosePolicyText(policy),
                choosing: (context, policy) => new ChooseSavedTabClose(context.PreferencesWorkspaceId, policy)),
            new SwitchRowDescription(SettingsItem.UnloadedSavedTabsStay, AppPreferenceSwitch.UnloadedSavedTabsStay),
            new SwitchRowDescription(SettingsItem.SavedTabFaviconReturnsToSavedUrl, AppPreferenceSwitch.SavedTabFaviconReturnsToSavedUrl,
                offered: context => context.Platform.Tabs.SupportsFaviconReturnToSavedUrl)
        ]),
        new(SettingsSection.SplitView, [new SwitchRowDescription(SettingsItem.SplitFocusFollowsMouse, AppPreferenceSwitch.SplitFocusFollowsMouse)],
            offered: context => context.Platform.Tabs.SupportsSplitFocusFollowingPointer),
        new(SettingsSection.Switching, [new SwitchRowDescription(SettingsItem.ShowsRecentTabs, AppPreferenceSwitch.ShowsRecentTabs)],
            offered: context => context.Platform.Tabs.SupportsRecentTabSwitcher),
        new(SettingsSection.Tidy, [new SurfaceRowDescription(SettingsItem.TabTidying, SettingsSurface.TabTidying)],
            offered: context => context.Platform.SupportsTabTidying),
        new(SettingsSection.SidebarWidgets, [
            new SurfaceRowDescription(SettingsItem.SidebarWidgets, SettingsSurface.SidebarWidgets,
                offered: context => !context.Platform.Sidebar.UsesCoreWidgetPreferences),
            new SwitchRowDescription(SettingsItem.ShowsNowPlaying, AppPreferenceSwitch.ShowsNowPlaying,
                offered: context => context.Platform.Sidebar.UsesCoreWidgetPreferences) {
                Reset = new SettingsRowReset(
                    isDefault: context => SidebarWidgetKind.NowPlaying.IsEnabled(context.Preferences),
                    restoring: context => new SetAppPreferenceSwitch(
                        context.PreferencesWorkspaceId, AppPreferenceSwitch.ShowsNowPlaying, true))
            }
        ],
            offered: context => context.Platform.Sidebar.SupportsWidgets)
    ];

    #endregion
}

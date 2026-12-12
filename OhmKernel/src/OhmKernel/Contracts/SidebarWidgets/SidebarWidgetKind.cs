namespace OhmKernel.Contracts;

/// The sidebar registrations, as in BrowserSidebarWidgetRegistration. The
/// update is mandatory where the updater runs. Media contributes one card per
/// document and can be turned off.
internal sealed record SidebarWidgetKind(string Name, int Order, AppPreferenceSwitch? Preference) {
    #region Static Variables

    internal static readonly SidebarWidgetKind SoftwareUpdate = new("ohm.software-update", 100, null);
    internal static readonly SidebarWidgetKind NowPlaying = new("ohm.now-playing", 200, AppPreferenceSwitch.ShowsNowPlaying);

    #endregion

    #region Actions - Visibility

    internal bool IsEnabled(AppPreferences preferences) => Preference?.IsOn(preferences) ?? true;

    #endregion
}

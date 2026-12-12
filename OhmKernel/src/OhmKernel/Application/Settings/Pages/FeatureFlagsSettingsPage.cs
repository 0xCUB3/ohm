using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// Feature Flags settings, as the Mac's `BrowserWebKitFeatureFlagSettingsPane`
/// and `BrowserChromiumFeatureFlagSettingsPane` show them: WebKit's performance
/// controls (background tab activity and Allow 120 FPS) where the platform and
/// default engine offer them, followed by the default engine's flag surface
/// (WebKit's flag list on the Mac, Chromium's embedded flags page on Mac and
/// Windows).
internal sealed class FeatureFlagsSettingsPage() : SettingsPageDescription(Sections) {
    #region Static Variables

    /// Whether the platform and its default engine expose WebKit's performance settings.
    private static readonly Func<SettingsPageContext, bool> OffersPerformance = context =>
        context.Platform.Pages.SupportsPerformanceSettings && (context.DefaultEngine?.SupportsPagePerformanceSettings ?? false);

    private static readonly IReadOnlyList<SettingsSectionDescription> Sections = [
        new(SettingsSection.Performance, [
            new SegmentedChoiceRowDescription<BackgroundPageActivity>(SettingsItem.BackgroundTabActivity,
                options: _ => BackgroundPageActivity.All,
                isSelected: (context, activity) => context.Pages.BackgroundActivity == activity,
                title: activity => new SettingsBackgroundPageActivityText(activity),
                choosing: (_, activity) => new SetBackgroundPageActivity(activity)),
            new SwitchRowDescription(SettingsItem.AllowsHighFrameRate,
                isOn: context => context.Pages.AllowsHighFrameRate,
                setting: (_, allowed) => new SetHighFrameRate(allowed),
                offered: context => context.Offers(OperatingSystemFeature.HighFrameRateFeatureFlag))
        ], offered: OffersPerformance),
        new(SettingsSection.EngineFeatureFlags, [
            new SurfaceRowDescription(SettingsItem.EngineFeatureFlags, SettingsSurface.EngineFeatureFlags)
        ], offered: context => context.Platform.SupportsFeatureFlags && context.Offers(EngineCapability.FeatureFlags))
    ];

    #endregion
}

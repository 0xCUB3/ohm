using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// Advanced settings, as the Mac's `BrowserAdvancedSettingsPane` shows them:
/// Setup actions, the route to Feature Flags where the platform and its
/// engines offer it, and data portability where the platform supports import
/// and export.
internal sealed class AdvancedSettingsPage() : SettingsPageDescription(Sections) {
    #region Static Variables

    private static readonly IReadOnlyList<SettingsSectionDescription> Sections = [
        new(SettingsSection.Setup, [
            new ActionRowDescription(SettingsItem.RerunOnboarding,
                _ => new SettingsImmediateCommit(new OpenSetup(SetupEntry.Rerun))),
            new ActionRowDescription(SettingsItem.ReviewAndCustomizeSetup,
                _ => new SettingsImmediateCommit(new OpenSetup(SetupEntry.ManualSetup)),
                offered: context => context.Platform.Setup.SupportsManualEntry),
            new ActionRowDescription(SettingsItem.ImportFromAnotherBrowser,
                _ => new SettingsImmediateCommit(new OpenSetup(SetupEntry.ImportBrowser)),
                offered: context => context.Platform.ImportsBrowsers)
        ]),
        new(SettingsSection.FeatureFlags, [
            new DestinationRowDescription(SettingsItem.FeatureFlags, () => SettingsDestination.FeatureFlags)
        ]),
        new(SettingsSection.ImportAndExport,
            [new SurfaceRowDescription(SettingsItem.DataPortability, SettingsSurface.DataPortability)],
            footnotes: [SettingsFootnote.DataPortabilityExclusions],
            offered: context => context.Platform.SupportsDataPortability)
    ];

    #endregion
}

using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// Shortcuts settings, as the Mac's `BrowserShortcutSettingsView` shows them:
/// one hand-drawn surface with search, Reset All, and grouped key recorders,
/// offered wherever the platform supports shortcut customization.
internal sealed class ShortcutsSettingsPage() : SettingsPageDescription(Sections) {
    #region Static Variables

    private static readonly IReadOnlyList<SettingsSectionDescription> Sections = [
        new(SettingsSection.Shortcuts, [
            new SurfaceRowDescription(SettingsItem.Shortcuts, SettingsSurface.Shortcuts,
                offered: context => context.Platform.SupportsShortcutCustomization)
        ])
    ];

    #endregion
}

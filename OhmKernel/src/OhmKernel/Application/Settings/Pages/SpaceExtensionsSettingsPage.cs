using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// The desktop interface's description of a Space's Extensions tab. The
/// platform draws the live registry because engine reports change its rows.
internal sealed class SpaceExtensionsSettingsPage() : SettingsPageDescription(Sections) {
    #region Static Variables

    private static readonly IReadOnlyList<SettingsSectionDescription> Sections = [
        new(SettingsSection.SpaceExtensions, [
            new SurfaceRowDescription(SettingsItem.SpaceExtensions, SettingsSurface.SpaceExtensions,
                enabled: context => !context.WorkspaceKind.IsPrivate)
        ])
    ];

    #endregion
}

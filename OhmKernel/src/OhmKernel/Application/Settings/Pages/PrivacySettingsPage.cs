using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// The Privacy page, as the Mac's `BrowserSystemPrivacySettingsPane` shows
/// it: what the operating system lets Ohm reach, where the platform lists
/// it, then each Space, which opens that Space's own Privacy, where Spaces
/// have pages of their own in Settings. Where they have none, as on iPhone
/// and iPad, the page picks a Space itself and shows its privacy
/// (`BrowserPrivacySettingsPane`), which the platform draws.
internal sealed class PrivacySettingsPage() : SettingsPageDescription(Sections) {
    #region Static Variables

    private static readonly IReadOnlyList<SettingsSectionDescription> Sections = [
        new(SettingsSection.SystemPermissions,
            [new SurfaceRowDescription(SettingsItem.SystemPermissions, SettingsSurface.SystemPermissions)],
            offered: context => context.Platform.ListsSystemPermissions),
        new(SettingsSection.SpacesPrivacy, [new SpaceLinksRowDescription(SettingsItem.SpacePrivacyLinks, () => SettingsSpaceTab.Privacy)],
            footnotes: [SettingsFootnote.EachSpaceKeepsPrivacy], offered: context => context.Platform.ListsSpacesInSettings),
        new(SettingsSection.ChosenSpacePrivacy,
            [new SurfaceRowDescription(SettingsItem.ChosenSpacePrivacy, SettingsSurface.ChosenSpacePrivacy)],
            offered: context => !context.Platform.ListsSpacesInSettings)
    ];

    #endregion
}

using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// About settings, as the Mac's `BrowserAboutSettingsPane` shows them: who
/// Ohm is, software updates where the platform manages its own, What's New
/// where the platform links to its release notes, and the community and
/// support links.
internal sealed class AboutSettingsPage() : SettingsPageDescription(Sections) {
    #region Static Variables

    private static readonly IReadOnlyList<SettingsSectionDescription> Sections = [
        new(SettingsSection.AppIdentity, [new SurfaceRowDescription(SettingsItem.AppIdentity, SettingsSurface.AppIdentity)]),
        new(SettingsSection.SoftwareUpdates,
            [new SurfaceRowDescription(SettingsItem.SoftwareUpdates, SettingsSurface.SoftwareUpdates)],
            offered: context => context.Platform.Updates.SupportsSoftwareUpdates),
        new(SettingsSection.ReleaseNotes, [new SurfaceRowDescription(SettingsItem.ReleaseNotes, SettingsSurface.ReleaseNotes)],
            offered: context => context.Platform.Updates.SupportsReleaseNotes),
        new(SettingsSection.CommunityAndSupport, [
            new LinkRowDescription(SettingsItem.ShareFeedback,
                _ => new SettingsImmediateCommit(new OpenSupportLink(SupportLink.Feedback))),
            new LinkRowDescription(SettingsItem.ReportIssue,
                _ => new SettingsImmediateCommit(new OpenSupportLink(SupportLink.Issues))),
            new LinkRowDescription(SettingsItem.ViewRoadmap,
                _ => new SettingsImmediateCommit(new OpenSupportLink(SupportLink.Roadmap)))
        ], footnotes: [SettingsFootnote.GitHubIsPublic])
    ];

    #endregion
}

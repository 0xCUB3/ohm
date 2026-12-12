using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// A Space's Privacy tab, as the Mac's `BrowserPrivacySettingsPane` shows it
/// for one Space: its lock, where the workspace locks Spaces
/// (`BrowserSpaceAccessPolicySection`), then how long it keeps each kind of
/// record, where a shorter time asks first since it deletes older records at
/// once (`BrowserDataRetentionSettingsSection`); then the choices it saved for
/// sites, where its engines ask for permissions, with Reset All, which asks
/// first (`BrowserSavedSitePermissionSection`), the sites that keep data in
/// it (`BrowserWebsiteDataSection`) and clearing what it browsed
/// (`BrowserClearBrowsingDataSection`), each list drawn by the platform, and
/// under them the note that a group shares all of it
/// (`BrowserSpaceGroupSharingNote`).
internal sealed class SpacePrivacySettingsPage() : SettingsPageDescription(Sections) {
    #region Static Variables

    private static readonly IReadOnlyList<SettingsSectionDescription> Sections = [
        new(SettingsSection.SpaceLock, [new SurfaceRowDescription(SettingsItem.SpaceLock, SettingsSurface.SpaceLock)],
            footnotes: [SettingsFootnote.LocksInBackground], offered: context => context.WorkspaceKind.LocksSpaces),
        new(SettingsSection.Keep, [
            Keeping(SettingsItem.KeepsHistory, DataRetentionCategory.History),
            Keeping(SettingsItem.KeepsArchivedTabs, DataRetentionCategory.Archive),
            Keeping(SettingsItem.KeepsDownloadRecords, DataRetentionCategory.Downloads)
        ], footnotes: [SettingsFootnote.DownloadRecordsStay]),
        new(SettingsSection.SitePermissions, [
            new SurfaceRowDescription(SettingsItem.SavedSitePermissions, SettingsSurface.SavedSitePermissions),
            new ActionRowDescription(SettingsItem.ResetSitePermissions, context => new SettingsConfirmedCommit(
                    new SettingsLabelText(SettingsLabel.ResetAll),
                    new SettingsLabelText(context.SharingPrimary is null
                        ? SettingsLabel.ResetPermissionsMessage
                        : SettingsLabel.ResetGroupPermissionsMessage),
                    new SettingsLabelText(SettingsLabel.ResetAll), IsDestructive: true, new ResetSpacePermissions(context.Space.Id)),
                isDestructive: true, offered: context => context.SpacePermissions.Count > 0, standsAtEnd: true)
        ], offered: context => context.Offers(EngineCapability.Permissions)),
        new(SettingsSection.WebsiteData, [new SurfaceRowDescription(SettingsItem.WebsiteData, SettingsSurface.WebsiteData)]),
        new(SettingsSection.ClearBrowsingData, [new SurfaceRowDescription(SettingsItem.ClearBrowsingData, SettingsSurface.ClearBrowsingData)]),
        new(SettingsSection.SpaceGroupSharing, [],
            footer: context => context.SharingPrimary is { } primary
                ? new SettingsLabelNamedText(SettingsLabel.SharedBySubSpaces, new SettingsLiteralText(primary.Settings.Name))
                : null)
    ];

    #endregion

    #region Actions - Rows

    /// The menu of how long the Space keeps `category`'s records: a longer
    /// time is kept at once, and a shorter one once the person confirms the
    /// Mac's question, which names the records and the time.
    private static MenuChoiceRowDescription<DataRetention> Keeping(SettingsItem item, DataRetentionCategory category) =>
        new(item,
            options: _ => DataRetention.All,
            isSelected: (context, retention) => Kept(context, category) == retention,
            title: retention => new SettingsDataRetentionText(retention),
            choosing: (context, retention) => new SetSpaceRecordRetention(context.WorkspaceId, context.Space.Id, category, retention),
            committing: (context, retention, intent) => retention.Shortens(Kept(context, category))
                ? new SettingsConfirmedCommit(
                    new SettingsLabelText(SettingsLabel.RetentionShorteningQuestion),
                    new SettingsLabelTextPairText(SettingsLabel.RetentionShorteningMessage, new SettingsRetainedRecordsText(category),
                        new SettingsDataRetentionPhraseText(retention)),
                    new SettingsLabelNamedText(SettingsLabel.UseRetention, new SettingsDataRetentionText(retention)),
                    IsDestructive: true, intent)
                : new SettingsImmediateCommit(intent));

    /// How long the Space keeps `category`'s records now.
    private static DataRetention Kept(SettingsPageContext context, DataRetentionCategory category) =>
        category.Of(context.Space.Settings.BrowsingPreferences.DataRetention);

    #endregion
}

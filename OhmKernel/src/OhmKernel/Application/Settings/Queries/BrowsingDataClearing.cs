using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// What Clear on a Space's privacy commits for the `Range` and `Categories`
/// the person chose, asked when they press it, as the Mac's
/// `BrowserClearBrowsingDataSection` asks before clearing: the question
/// naming the Space, its message naming the range and the categories as a
/// list, and, once confirmed, `ClearSpaceBrowsingData` under `RequestId`,
/// which the platform names so it can say how the clearing went. Refused with
/// `UnknownWorkspace`, `UnknownSpace`, or `NoBrowsingDataCategory` when no
/// category is chosen.
[RefreshedBy(typeof(SpaceSettingsChanged), typeof(SpacesChanged))]
public sealed record BrowsingDataClearing(Guid WorkspaceId, Guid SpaceId, Guid RequestId, BrowsingDataRange Range,
    IReadOnlyList<BrowsingDataCategory> Categories) : Query<SettingsConfirmedCommit> {
    #region Actions - Answering

    internal override SettingsConfirmedCommit Answer(OhmApp app) {
        ArgumentNullException.ThrowIfNull(Range);
        var chosen = BrowsingDataCategory.All.Where(Categories.Contains).ToArray();
        if (chosen.Length == 0) throw new Rejected(new NoBrowsingDataCategory());
        var space = SettingsPageContext.Create(app, WorkspaceId, [], SpaceId).Space;
        return new SettingsConfirmedCommit(
            new SettingsLabelNamedText(SettingsLabel.ClearBrowsingDataQuestion, new SettingsLiteralText(space.Settings.Name)),
            new SettingsLabelTextPairText(SettingsLabel.ClearBrowsingDataMessage, new SettingsBrowsingDataRangeText(Range),
                new SettingsJoinedText(TextJoinStyle.Conjunction, [.. chosen.Select(category => new SettingsBrowsingDataCategoryText(category))])),
            new SettingsLabelText(SettingsLabel.Clear), IsDestructive: true,
            new ClearSpaceBrowsingData(WorkspaceId, SpaceId, RequestId, Range, chosen));
    }

    #endregion
}

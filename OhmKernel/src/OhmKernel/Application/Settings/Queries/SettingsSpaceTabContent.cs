using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// What `Tab` of the page of the Space `SpaceId` shows, in the workspace
/// `WorkspaceId` names, on a system that offers `SystemFeatures`: its groups
/// and rows as this device offers them now, as `SettingsPageContent` answers a
/// destination's page. Only a tab whose content the core describes may be
/// asked for; asking for another is a programming error. Refused with
/// `UnknownWorkspace` for a workspace this device does not hold, and
/// `UnknownSpace` for a Space the workspace does not hold. It is answered
/// for a locked Space too, whose settings the session publishes anyway; the
/// platform shows them only once the Space is unlocked. A Space's settings,
/// the Spaces joining or leaving its group, the Space deletions under way, the
/// device's search providers, where downloads go and the choices the Space
/// saved for sites each change what it shows.
[RefreshedBy(
    typeof(DownloadPreferencesChanged),
    typeof(SearchCatalogChanged),
    typeof(SitePermissionsChanged),
    typeof(SpaceSettingsChanged),
    typeof(SpacesChanged),
    typeof(WorkspaceChanged))]
public sealed record SettingsSpaceTabContent(SettingsSpaceTab Tab, Guid WorkspaceId, Guid SpaceId,
    IReadOnlyList<OperatingSystemFeature> SystemFeatures) : Query<SettingsPageContentAnswer> {
    #region Actions - Answering

    internal override SettingsPageContentAnswer Answer(OhmApp app) {
        ArgumentNullException.ThrowIfNull(Tab);
        return Tab.Content(SettingsPageContext.Create(app, WorkspaceId, SystemFeatures, SpaceId));
    }

    #endregion
}

using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// What `Destination`'s page shows for the workspace `WorkspaceId` names, on
/// a system that offers `SystemFeatures`: its sections and rows as this device
/// offers them now, with each row's present value and what changing it
/// commits. Only a destination that describes its page may be asked for;
/// asking for another is a programming error. Refused with `UnknownWorkspace`
/// for a workspace this device does not hold. Search's rows read the
/// device's search catalog, so its change refreshes the page too.
[RefreshedBy(
    typeof(AppPreferencesChanged),
    typeof(DeviceAppearanceChanged),
    typeof(EnginesChanged),
    typeof(FilterListsChanged),
    typeof(LinkPreferencesChanged),
    typeof(PagePreferencesChanged),
    typeof(SearchCatalogChanged),
    typeof(ShortcutsChanged),
    typeof(SiteContentBlockingChanged),
    typeof(SpaceSettingsChanged),
    typeof(SpacesChanged),
    typeof(WorkspaceChanged),
    typeof(WorkspaceClosed),
    typeof(WorkspaceOpened))]
public sealed record SettingsPageContent(SettingsDestination Destination, Guid WorkspaceId,
    IReadOnlyList<OperatingSystemFeature> SystemFeatures, Guid? WindowId = null) : Query<SettingsPageContentAnswer> {
    #region Actions - Answering

    internal override SettingsPageContentAnswer Answer(OhmApp app) {
        ArgumentNullException.ThrowIfNull(Destination);
        return Destination.Content(SettingsPageContext.Create(app, WorkspaceId, SystemFeatures, windowId: WindowId));
    }

    #endregion
}

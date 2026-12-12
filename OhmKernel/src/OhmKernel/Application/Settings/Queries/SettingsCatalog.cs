using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The Settings destinations and per-Space tabs this device offers now,
/// filtered by its platform and the capabilities its registered engines offer.
[RefreshedBy(typeof(EnginesChanged))]
public sealed record SettingsCatalog : Query<SettingsCatalogAnswer> {
    #region Actions - Answering

    internal override SettingsCatalogAnswer Answer(OhmApp app) {
        var platform = app.Device.Platform;
        var capabilities = app.RegisteredEngines().Offered;
        var offered = SettingsDestination.All
            .Where(destination => destination.IsOffered(platform, capabilities.Contains, app.HasNativeLoginTestSession))
            .ToArray();
        return new(
            Leading: [.. offered.Where(destination => destination.Placement.ListsInLeading(platform))],
            Trailing: [.. offered.Where(destination => destination.Placement.ListsInTrailing(platform))],
            Offered: offered,
            SpaceTabs: [.. SettingsSpaceTab.All.Where(tab => tab.IsOffered(platform, capabilities.Contains))]);
    }

    #endregion
}

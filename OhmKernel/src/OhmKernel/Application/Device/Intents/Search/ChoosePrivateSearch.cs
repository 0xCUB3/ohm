using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Makes the provider named `ProviderName` the default search in private
/// windows, as the Private windows row of Settings chooses it, naming the
/// provider rather than carrying it. Refused as `ChooseDefaultSearch` is.
public sealed record ChoosePrivateSearch(string ProviderName) : SearchCatalogIntent {
    #region Actions - Device

    internal override void Apply(Device device, DeviceTurn turn) =>
        device.ReviseSearchCatalog(turn.Changes, catalog => catalog.ChoosingPrivate(catalog.Named(ProviderName)
            ?? throw new Rejected(new UnknownSearchEngine(EngineId: null))));

    #endregion
}

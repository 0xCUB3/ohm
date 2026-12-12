using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Makes the provider named `ProviderName` the device's default search, as
/// the Default search row of Settings chooses it, naming the provider rather
/// than carrying it. Refused with `UnknownSearchEngine` for a name the device
/// does not keep and `UnsuitableDefaultSearch` for a website.
public sealed record ChooseDefaultSearch(string ProviderName) : SearchCatalogIntent {
    #region Actions - Device

    internal override void Apply(Device device, DeviceTurn turn) =>
        device.ReviseSearchCatalog(turn.Changes, catalog => catalog.Choosing(catalog.Named(ProviderName)
            ?? throw new Rejected(new UnknownSearchEngine(EngineId: null))));

    #endregion
}

using OhmKernel.Application;
using OhmKernel.Domain;

namespace OhmKernel.Contracts;

#region Types

/// The filter's provider is no longer offered.
/// `Name`: The catalog name of the provider.
public sealed record PaletteProviderUnavailable(string Name) : Rejection;

#endregion

/// Narrows the palette to a provider it offers.
/// `Name`: The catalog name of the provider to enter.
public sealed record PaletteProviderFilter(string Name) : PaletteNarrowing {
    #region Actions - Ranking

    /// Resolves the provider through the current offered catalog.
    internal override PaletteRankingInput Apply(PaletteRankingInput question, SearchCatalog catalog) {
        var provider = catalog.Named(Name);
        if (provider is null || !catalog.IsEnabled(provider)) throw new Rejected(new PaletteProviderUnavailable(Name));
        return question with { Provider = provider };
    }

    #endregion
}

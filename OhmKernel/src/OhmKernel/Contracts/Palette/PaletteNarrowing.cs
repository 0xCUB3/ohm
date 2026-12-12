using OhmKernel.Application;
using OhmKernel.Domain;

namespace OhmKernel.Contracts;

/// The filter the palette currently applies to typed text.
[ContractUnion]
public abstract record PaletteNarrowing {
    #region Abstract Methods

    /// Applies this filter to the shared ranker's inputs.
    internal abstract PaletteRankingInput Apply(PaletteRankingInput question, SearchCatalog catalog);

    #endregion
}

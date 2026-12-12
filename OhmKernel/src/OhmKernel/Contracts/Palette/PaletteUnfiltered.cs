using OhmKernel.Application;
using OhmKernel.Domain;

namespace OhmKernel.Contracts;

/// Runs the palette normally, including recognition of typed notation.
public sealed record PaletteUnfiltered() : PaletteNarrowing {
    #region Actions - Ranking

    /// Leaves the ranker's inputs unfiltered.
    internal override PaletteRankingInput Apply(PaletteRankingInput question, SearchCatalog catalog) => question;

    #endregion
}

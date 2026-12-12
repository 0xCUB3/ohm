using OhmKernel.Application;
using OhmKernel.Domain;

namespace OhmKernel.Contracts;

/// Narrows the palette to one kind of result.
/// `Scope`: The scope the field entered.
public sealed record PaletteScopeFilter(PaletteScope Scope) : PaletteNarrowing {
    #region Actions - Ranking

    /// Applies the named scope.
    internal override PaletteRankingInput Apply(PaletteRankingInput question, SearchCatalog catalog) => question with { Scope = Scope };

    #endregion
}

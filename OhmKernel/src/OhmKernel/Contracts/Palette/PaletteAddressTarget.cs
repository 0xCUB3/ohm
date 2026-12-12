using OhmKernel.Application;
using OhmKernel.Domain;

namespace OhmKernel.Contracts;

/// Opens the row's address.
/// `Address`: The address the ranker picked.
/// `HttpFallback`: The fallback offered for a schemeless address.
public sealed record PaletteAddressTarget(string Address, string? HttpFallback) : PalettePickTarget {
    #region Actions - Opening

    /// Uses the opening's commit path.
    internal override void Apply(CommitPalettePick pick, PaletteCommitContext context) => pick.Open(this, context);

    /// The memory may learn only the picked address.
    internal override bool AllowsMemory(RememberPalettePick remember, PaletteCommitContext context) =>
        remember.Destination == PaletteDestination.Address(Address) && remember.Address == Address;

    #endregion
}

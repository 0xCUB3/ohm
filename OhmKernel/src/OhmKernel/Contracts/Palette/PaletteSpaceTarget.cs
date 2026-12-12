using OhmKernel.Application;
using OhmKernel.Domain;

namespace OhmKernel.Contracts;

/// Shows another Space in the window.
/// `SpaceId`: The destination Space.
public sealed record PaletteSpaceTarget(Guid SpaceId) : PalettePickTarget {
    #region Actions - Selection

    /// Shows the Space through the window's pager commit path.
    internal override void Apply(CommitPalettePick pick, PaletteCommitContext context) => pick.ShowSpace(SpaceId, context);

    /// The memory may learn only the picked Space.
    internal override bool AllowsMemory(RememberPalettePick remember, PaletteCommitContext context) =>
        remember.Address is null && remember.Destination == PaletteDestination.Named(PaletteDestinationKind.Space, SpaceId.ToString("D"));

    #endregion
}

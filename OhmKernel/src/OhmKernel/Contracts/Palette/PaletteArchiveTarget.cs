using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Restores an archived tab in the origin Space.
/// `TabId`: The archived tab to restore.
public sealed record PaletteArchiveTarget(Guid TabId) : PalettePickTarget {
    #region Actions - Restoration

    /// Runs the archive's restore path.
    internal override void Apply(CommitPalettePick pick, PaletteCommitContext context) => pick.Restore(TabId, context);

    /// Archived rows do not learn choices.
    internal override bool AllowsMemory(RememberPalettePick remember, PaletteCommitContext context) => false;

    #endregion
}

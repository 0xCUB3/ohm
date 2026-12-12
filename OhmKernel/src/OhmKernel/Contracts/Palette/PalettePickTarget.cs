using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The subject a core-owned pick acts on.
[ContractUnion]
public abstract record PalettePickTarget {
    #region Abstract Methods

    /// Commits this target inside the palette's turn.
    internal abstract void Apply(CommitPalettePick pick, PaletteCommitContext context);

    /// Whether the proposed memory belongs to this target before it runs.
    internal abstract bool AllowsMemory(RememberPalettePick remember, PaletteCommitContext context);

    #endregion
}

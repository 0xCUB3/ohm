namespace OhmKernel.Contracts;

/// The lines a record last displayed for its address, kept with the spelling
/// they were read from, so a record copied with `with`, or made again by the
/// same owner, reads them again without parsing until its address changes.
/// It is never part of a record's value: every one equals every other, so two
/// records with the same fields compare equal whatever each has read. A read
/// replaces the whole entry at once, so records that share one from any
/// thread at worst parse again.
internal sealed class DisplayedAddress {
    #region Types

    /// A spelling and the lines it displays.
    private sealed record Entry(string Spelling, AddressLines? Lines);

    #endregion

    #region Static Variables

    /// The spelling any record read last, so a page and the tab it shows,
    /// which take a new address together, parse it once between them.
    private static volatile Entry? recent;

    #endregion

    #region Variables

    /// The spelling this record, or the records it was copied from or made
    /// beside, read last.
    private volatile Entry? last;

    #endregion

    #region Actions - Reading

    /// The lines `spelling` displays, as `WebAddress.Display` reads them:
    /// the ones read last when it is the same spelling, and null for none.
    public AddressLines? Lines(string? spelling) {
        if (string.IsNullOrEmpty(spelling)) return null;
        if (last is { } entry && string.Equals(entry.Spelling, spelling, StringComparison.Ordinal)) return entry.Lines;
        if (recent is not { } read || !string.Equals(read.Spelling, spelling, StringComparison.Ordinal))
            recent = read = new Entry(spelling, new WebAddress(spelling).Display());
        last = read;
        return read.Lines;
    }

    #endregion

    #region Actions - Equality

    /// Every memo equals every other, so it never sets two records apart.
    public override bool Equals(object? obj) => obj is DisplayedAddress;

    /// One hash for every memo, as every memo is equal.
    public override int GetHashCode() => 0;

    #endregion
}

using OhmKernel.Application;

namespace OhmKernel.Contracts;

#region Types

/// The selected ordinal (counted from one) and total for a counted match.
public sealed record FindBarCount(int Ordinal, int Total);

/// A completed search's status and any count it can show.
public sealed record FindBarReading(FindBarStatus Status, FindBarCount? Count);

#endregion

/// Interprets a successful engine find completion. Refreshes on no changes.
/// Zero or negative matches read as no match; a positive total with a valid
/// one-based ordinal reads as found with that count; a positive total without
/// a valid ordinal, or a null total, reads as found without a count.
public sealed record DescribeFindCompletion(int? Matches, int ActiveMatch) : StandaloneQuery<FindBarReading> {
    #region Actions - Answering

    internal override FindBarReading Answer(StandaloneContext context) {
        if (Matches is <= 0) return new(FindBarStatus.NoMatch, Count: null);
        if (Matches is { } total && ActiveMatch > 0 && ActiveMatch <= total)
            return new(FindBarStatus.Found, new FindBarCount(ActiveMatch, total));
        return new(FindBarStatus.Found, Count: null);
    }

    #endregion
}

namespace OhmKernel.Application;

/// The version a release shows, such as `0.11.92`, read as dotted
/// nonnegative decimal numbers and ordered number by number, as the Mac's
/// `String.compare(_:options: .numeric)` orders the versions its updater
/// compares: `1.10` follows `1.9`, and `2.0.1` follows `2.0`. Any number of
/// digits orders correctly, since numbers compare by their digits rather
/// than as integers that could overflow.
///
/// The grammar is deliberate and closed: around white space, at most
/// `MaximumLength` characters of ASCII digits and dots, with no empty number
/// before, between or after the dots. Anything else that is not empty is
/// not a version this gate can order, and the gate refuses it rather than
/// letting the build decide: a sign, a suffix, a digit of another script,
/// a space inside, an invisible character, or an over-long number.
internal sealed class DisplayedVersion : IComparable<DisplayedVersion> {
    #region Static Variables

    /// The longest text read as a version: far beyond any release's, short
    /// enough that a feed's text costs nothing to compare.
    private const int MaximumLength = 64;

    #endregion

    #region Variables

    /// Each number, with its leading zeros taken off, so equal numbers spell the same digits.
    private readonly IReadOnlyList<string> numbers;

    #endregion

    #region Constructors

    private DisplayedVersion(IReadOnlyList<string> numbers) {
        this.numbers = numbers;
    }

    #endregion

    #region Actions - Reading

    /// The version `text` spells, around any surrounding white space, or
    /// null when it is not in the grammar.
    public static DisplayedVersion? Read(string text) {
        ArgumentNullException.ThrowIfNull(text);
        string trimmed = text.Trim();
        if (trimmed.Length is 0 or > MaximumLength) return null;
        var parts = trimmed.Split('.');
        if (parts.Any(part => part.Length == 0 || !part.All(char.IsAsciiDigit))) return null;
        return new([.. parts.Select(part => part.TrimStart('0') is { Length: > 0 } digits ? digits : "0")]);
    }

    #endregion

    #region Actions - Ordering

    /// Orders number by number; where one version's numbers run out first,
    /// the one with more numbers follows, as the Mac's numeric comparison
    /// orders `2.0.1` after `2.0`.
    public int CompareTo(DisplayedVersion? other) {
        if (other is null) return 1;
        foreach (var (mine, theirs) in numbers.Zip(other.numbers)) {
            int order = mine.Length != theirs.Length
                ? mine.Length.CompareTo(theirs.Length)
                : string.CompareOrdinal(mine, theirs);
            if (order != 0) return Math.Sign(order);
        }
        return numbers.Count.CompareTo(other.numbers.Count);
    }

    /// Whether a release showing `offered` must be refused against a running
    /// build showing `running`: where both show something, it is refused when
    /// either is outside the grammar or `offered` does not follow `running`,
    /// as the Mac's updater refuses a stale offer. Where either is missing or
    /// blank, nothing here refuses it and the build decides, as on the Mac.
    /// Both are read as the feed and the packaging spelled them, before any
    /// cleaning for display.
    public static bool Regresses(string? offered, string? running) {
        if (string.IsNullOrWhiteSpace(offered) || string.IsNullOrWhiteSpace(running)) return false;
        return Read(offered) is not { } offeredVersion || Read(running) is not { } runningVersion ||
            offeredVersion.CompareTo(runningVersion) <= 0;
    }

    #endregion
}

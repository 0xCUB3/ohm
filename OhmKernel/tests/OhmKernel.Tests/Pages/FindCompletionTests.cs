using OhmKernel.Application;
using OhmKernel.Contracts;

using Xunit;

namespace OhmKernel.Tests;

/// What a completed find-in-page result means across zero, counted, uncounted,
/// and out-of-range ordinals.
public sealed partial class BrowserContractsTests {
    /// Zero or negative totals read as no match; a positive total with a valid
    /// one-based ordinal reads as found with that count; a positive total with
    /// an out-of-range ordinal, or a null total, reads as found without a count.
    [Fact]
    public void DescribeFindCompletionInterpretsMatchTotalsAndOrdinals() {
        using var app = new OhmApp(new AppConfiguration(null, DevicePlatform.Windows));
        FindBarReading Describe(int? matches, int active) => app.Query(new DescribeFindCompletion(matches, active));

        // Zero and negative totals -> NoMatch, no count.
        Assert.Equal(new FindBarReading(FindBarStatus.NoMatch, Count: null), Describe(0, 0));
        Assert.Equal(new FindBarReading(FindBarStatus.NoMatch, Count: null), Describe(0, 1));
        Assert.Equal(new FindBarReading(FindBarStatus.NoMatch, Count: null), Describe(-1, 1));

        // Positive total with valid one-based ordinal -> Found with count.
        Assert.Equal(new FindBarReading(FindBarStatus.Found, new FindBarCount(1, 1)), Describe(1, 1));
        Assert.Equal(new FindBarReading(FindBarStatus.Found, new FindBarCount(3, 5)), Describe(5, 3));
        Assert.Equal(new FindBarReading(FindBarStatus.Found, new FindBarCount(5, 5)), Describe(5, 5));

        // Positive total with invalid ordinal -> Found without count.
        Assert.Equal(new FindBarReading(FindBarStatus.Found, Count: null), Describe(5, 0));
        Assert.Equal(new FindBarReading(FindBarStatus.Found, Count: null), Describe(5, -1));
        Assert.Equal(new FindBarReading(FindBarStatus.Found, Count: null), Describe(5, 6));

        // Null total (engine matched without counting) -> Found without count.
        Assert.Equal(new FindBarReading(FindBarStatus.Found, Count: null), Describe(null, 0));
        Assert.Equal(new FindBarReading(FindBarStatus.Found, Count: null), Describe(null, 1));
    }
}

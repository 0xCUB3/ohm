using System.Globalization;

namespace OhmKernel.Contracts;

#region Types

/// One resolved time-section heading for a moment in a utility list.
internal sealed record UtilityTimeHeading(
    string Id,
    UtilityTimeSection Section,
    UtilityText Title,
    DateTimeOffset SortDate);

#endregion

/// The time buckets a utility list groups its rows into, matching the Mac's
/// `BrowserUtilityTimeSection`: Today, days ago within the past week, weeks ago
/// up to six weeks, then calendar months. Each member carries its own matching
/// rule and heading builder over the caller-supplied local calendar. `All` is
/// append-only, since a section travels as its index.
public sealed class UtilityTimeSection {
    #region Static Variables

    private const int DaysInWeek = 7;
    private const int DaysBeforeMonths = 42;

    public static readonly UtilityTimeSection Today = new(
        name: "today",
        title: "Today",
        titleFormat: null,
        matches: daysAgo => daysAgo == 0,
        describe: (self, _, _, calendar) => {
            var localToday = calendar.LocalMidnight.ToOffset(calendar.UtcOffset);
            return new($"day-{localToday:yyyy-MM-dd}", self, new UtilityTimeSectionTitleText(self), calendar.LocalMidnight);
        });

    public static readonly UtilityTimeSection DaysAgo = new(
        name: "daysAgo",
        title: null,
        titleFormat: "%lld days ago",
        matches: daysAgo => daysAgo is >= 1 and < DaysInWeek,
        describe: (self, daysAgo, _, calendar) => {
            var dayStart = calendar.LocalDayStart(daysAgo);
            var localDay = dayStart.ToOffset(calendar.UtcOffset);
            return new($"day-{localDay:yyyy-MM-dd}", self, new UtilityTimeSectionCountText(self, daysAgo), dayStart);
        });

    public static readonly UtilityTimeSection WeeksAgo = new(
        name: "weeksAgo",
        title: null,
        titleFormat: "%lld weeks ago",
        matches: daysAgo => daysAgo is >= DaysInWeek and < DaysBeforeMonths,
        describe: (self, daysAgo, _, calendar) => {
            int weeks = Math.Max(daysAgo / DaysInWeek, 1);
            return new($"week-{weeks.ToString(CultureInfo.InvariantCulture)}", self,
                new UtilityTimeSectionCountText(self, weeks), calendar.LocalDayStart(weeks * DaysInWeek));
        });

    public static readonly UtilityTimeSection Month = new(
        name: "month",
        title: null,
        titleFormat: null,
        matches: daysAgo => daysAgo >= DaysBeforeMonths,
        describe: (self, _, moment, calendar) => {
            var local = calendar.LocalDateOf(moment);
            var monthStart = new DateTimeOffset(local.Year, local.Month, 1, 0, 0, 0, calendar.UtcOffset);
            // Noon UTC on the 15th falls in the same month at every offset, so the platform names this month
            // in the person's calendar whatever offset the month had, as today's offset may not be its own.
            var midMonth = new DateTimeOffset(local.Year, local.Month, 15, 12, 0, 0, TimeSpan.Zero);
            return new($"month-{monthStart:yyyy-MM}", self, new UtilityDateText(midMonth, DateTextStyle.MonthYear),
                monthStart);
        });

    public static IReadOnlyList<UtilityTimeSection> All { get; } = [Today, DaysAgo, WeeksAgo, Month];

    #endregion

    #region Variables

    private readonly Func<int, bool> matches;
    private readonly Func<UtilityTimeSection, int, DateTimeOffset, UtilityCalendar, UtilityTimeHeading> describe;

    public string Name { get; }

    /// The fixed heading for a section that does not take a count or month, or null.
    [Localized]
    public string? Title { get; }

    /// The localized count format (`%lld days ago`, `%lld weeks ago`), or null.
    [Localized(IsFormat = true)]
    public string? TitleFormat { get; }

    #endregion

    #region Constructors

    private UtilityTimeSection(string name, string? title, string? titleFormat,
        Func<int, bool> matches, Func<UtilityTimeSection, int, DateTimeOffset, UtilityCalendar, UtilityTimeHeading> describe) {
        Name = name;
        Title = title;
        TitleFormat = titleFormat;
        this.matches = matches;
        this.describe = describe;
    }

    #endregion

    #region Actions - Lookup

    public static UtilityTimeSection? Named(string? name) => All.FirstOrDefault(section => section.Name == name);

    #endregion

    #region Actions - Grouping

    /// The time-section heading for `moment` under `calendar`.
    internal static UtilityTimeHeading Of(DateTimeOffset moment, UtilityCalendar calendar) {
        int daysAgo = calendar.DaysAgo(moment);
        var section = All.First(candidate => candidate.matches(daysAgo));
        return section.describe(section, daysAgo, moment, calendar);
    }

    #endregion
}

namespace OhmKernel.Contracts;

/// The person's local calendar boundaries for one utility list query, supplied
/// by the platform so the core never reads a system time zone of its own.
internal sealed class UtilityCalendar {
    #region Static Variables

    private const int MaximumOffsetMinutes = 14 * 60;

    #endregion

    #region Variables

    /// The current instant the query evaluates against.
    public DateTimeOffset Now { get; }

    /// The UTC instant of local midnight starting today.
    public DateTimeOffset LocalMidnight { get; }

    /// The local UTC offset, clamped to the range `DateTimeOffset` supports.
    public TimeSpan UtcOffset { get; }

    /// The UTC instant of local midnight starting tomorrow.
    public DateTimeOffset NextMidnight => LocalMidnight.AddDays(1);

    /// The inclusive cutoff for the Past Week history filter (7 days before `Now`).
    public DateTimeOffset PastWeekCutoff => Now.AddDays(-7);

    /// The inclusive cutoff for the Past Month history filter (1 calendar month before `Now`).
    public DateTimeOffset PastMonthCutoff => Now.ToOffset(UtcOffset).AddMonths(-1);

    #endregion

    #region Constructors

    public UtilityCalendar(DateTimeOffset now, DateTimeOffset localMidnight, int utcOffsetMinutes) {
        Now = now;
        LocalMidnight = localMidnight;
        UtcOffset = TimeSpan.FromMinutes(Math.Clamp(utcOffsetMinutes, -MaximumOffsetMinutes, MaximumOffsetMinutes));
    }

    #endregion

    #region Actions - Calendar

    /// Whether `moment` falls on today's local calendar day.
    public bool IsSameDay(DateTimeOffset moment) => moment >= LocalMidnight && moment < NextMidnight;

    /// Whole calendar days between `moment` (clamped at `Now`) and today.
    public int DaysAgo(DateTimeOffset moment) {
        var shown = moment > Now ? Now : moment;
        if (shown >= LocalMidnight) return 0;
        return (int)Math.Ceiling((LocalMidnight - shown).TotalDays);
    }

    /// The local midnight `daysAgo` days before today.
    public DateTimeOffset LocalDayStart(int daysAgo) => LocalMidnight.AddDays(-daysAgo);

    /// `moment` (clamped at `Now`) expressed in the person's local offset.
    public DateTimeOffset LocalDateOf(DateTimeOffset moment) => (moment > Now ? Now : moment).ToOffset(UtcOffset);

    #endregion
}

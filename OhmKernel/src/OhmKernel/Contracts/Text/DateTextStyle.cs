namespace OhmKernel.Contracts;

#region Types

/// How a `DateTextStyle` formats the month component of a calendar date.
public enum DateMonthFormat {
    None,
    Wide,
    Abbreviated,
    Numeric
}

#endregion

/// A locale-formatted calendar date style carried by text-resolving unions.
/// `All` is append-only, since a style travels as its index.
public sealed class DateTextStyle {
    #region Static Variables

    public static readonly DateTextStyle MonthYear = new(
        name: "monthYear",
        includesYear: true,
        month: DateMonthFormat.Wide,
        includesDay: false,
        includesTime: false,
        jsYear: "numeric",
        jsMonth: "long",
        jsDay: null,
        jsHour: null,
        jsMinute: null);

    public static IReadOnlyList<DateTextStyle> All { get; } = [MonthYear];

    #endregion

    #region Variables

    public string Name { get; }
    public bool IncludesYear { get; }
    public DateMonthFormat Month { get; }
    public bool IncludesDay { get; }
    public bool IncludesTime { get; }
    public string? JsYear { get; }
    public string? JsMonth { get; }
    public string? JsDay { get; }
    public string? JsHour { get; }
    public string? JsMinute { get; }

    #endregion

    #region Constructors

    private DateTextStyle(string name, bool includesYear, DateMonthFormat month, bool includesDay, bool includesTime,
        string? jsYear, string? jsMonth, string? jsDay, string? jsHour, string? jsMinute) {
        Name = name;
        IncludesYear = includesYear;
        Month = month;
        IncludesDay = includesDay;
        IncludesTime = includesTime;
        JsYear = jsYear;
        JsMonth = jsMonth;
        JsDay = jsDay;
        JsHour = jsHour;
        JsMinute = jsMinute;
    }

    #endregion

    #region Actions - Lookup

    /// The date style with `name`, or null when no style carries it.
    public static DateTextStyle? Named(string? name) => All.FirstOrDefault(style => style.Name == name);

    #endregion
}

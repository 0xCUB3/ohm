using System.Globalization;
using System.Text.RegularExpressions;

using OhmKernel.Contracts;
using OhmKernel.Generator;

namespace OhmKernel.Tests;

/// Reads `UtilityText` into the English a person reads, as a platform resolves
/// what the core sent: a label's words, the String Catalog's English plural
/// form for a count, and dates, sizes, durations and percentages as the Mac's
/// Foundation formats write them in English, the date in `TimeZone`. One
/// method reads each case, chosen by the case's type.
internal sealed partial class EnglishUtilityText {
    #region Static Variables

    private static readonly string[] SizeUnits = ["KB", "MB", "GB", "TB"];
    private static readonly (string Name, long Seconds)[] DurationUnits = [("hr", 3600), ("min", 60), ("sec", 1)];

    #endregion

    #region Variables

    private readonly StringCatalog catalog;

    /// The time zone of the person's calendar.
    public TimeZoneInfo TimeZone { get; }

    #endregion

    #region Constructors

    public EnglishUtilityText(StringCatalog catalog, TimeZoneInfo timeZone) {
        this.catalog = catalog;
        TimeZone = timeZone;
    }

    #endregion

    #region Actions - Reading

    /// The English words `text` resolves to.
    public string Read(UtilityText text) => Case((dynamic)text);

    private string Case(UtilityLiteralText text) => text.Text;

    private string Case(UtilityLabelText text) => text.Label.Text;

    private string Case(UtilityCountText text) => Counted(text.Label.Text, text.Count, text.Count);

    private string Case(UtilityFormattedText text) => Filled(text.Label.Text, Read(text.Argument));

    private string Case(UtilityPairText text) => Filled(text.Label.Text, Read(text.First), Read(text.Second));

    private string Case(UtilityNamedCountText text) => Counted(text.Label.Text, text.Count, Read(text.Argument), text.Count);

    private string Case(UtilityTimeSectionTitleText text) =>
        text.Section.Title ?? throw new InvalidOperationException($"{text.Section.Name} has no fixed heading.");

    private string Case(UtilityTimeSectionCountText text) =>
        Counted(text.Section.TitleFormat ?? throw new InvalidOperationException($"{text.Section.Name} counts nothing."),
            text.Count, text.Count);

    private string Case(UtilitySurfaceEmptyTitleText text) => text.Surface.EmptyTitle;

    private string Case(UtilitySurfaceEmptyDescriptionText text) => text.Surface.EmptyDescription;

    private string Case(UtilitySurfaceNoResultsText text) => Filled(text.Surface.NoResultsFormat, Read(text.Query));

    private string Case(UtilityArchiveReasonText text) => text.Reason.Title;

    private string Case(UtilityDownloadDestinationText text) => text.Destination.Title;

    private string Case(UtilityDownloadPhaseText text) =>
        text.Phase.Title ?? throw new InvalidOperationException($"{text.Phase.Name} has no title.");

    private string Case(UtilityDownloadFailureText text) => text.Failure.Message;

    /// `Date.FormatStyle.dateTime.month(.wide).year()` in the person's time zone.
    private string Case(UtilityDateText text) {
        if (text.Style != DateTextStyle.MonthYear) {
            throw new InvalidOperationException($"Reads only {DateTextStyle.MonthYear.Name}, not {text.Style.Name}.");
        }
        return TimeZoneInfo.ConvertTime(text.Date, TimeZone).ToString("MMMM yyyy", CultureInfo.InvariantCulture);
    }

    /// `ByteCountFormatStyle`, `.file` or `.binary` by the style's unit base.
    private string Case(UtilityByteSizeText text) {
        double size = Math.Max(text.Bytes, 0L);
        if (size < text.Style.UnitBase) {
            return size == 1 ? "1 byte" : $"{size.ToString(CultureInfo.InvariantCulture)} bytes";
        }
        int unit = -1;
        while (size >= text.Style.UnitBase && unit < SizeUnits.Length - 1) {
            size /= text.Style.UnitBase;
            unit++;
        }
        string digits = size >= 100 ? "0" : "0.#";
        return $"{Math.Round(size, 1, MidpointRounding.AwayFromZero).ToString(digits, CultureInfo.InvariantCulture)} {SizeUnits[unit]}";
    }

    /// `Duration.UnitsFormatStyle` in hours, minutes and seconds, abbreviated,
    /// at most the style's number of units.
    private string Case(UtilityDurationText text) {
        long left = Math.Max(1, (long)Math.Round(text.Duration.TotalSeconds, MidpointRounding.AwayFromZero));
        var shown = DurationUnits.SkipWhile(unit => left < unit.Seconds).Take(text.Style.MaximumUnitCount).ToList();
        var parts = new List<string>();
        for (int index = 0; index < shown.Count; index++) {
            var (name, seconds) = shown[index];
            double whole = (double)left / seconds;
            long amount = index == shown.Count - 1 ? (long)Math.Round(whole, MidpointRounding.AwayFromZero) : (long)whole;
            left -= amount * seconds;
            if (amount > 0) {
                parts.Add($"{amount.ToString(CultureInfo.InvariantCulture)} {name}");
            }
        }
        return string.Join(", ", parts);
    }

    /// `.percent` or `.number`, with no fraction digits.
    private string Case(UtilityNumberText text) {
        double shown = text.Style.IsPercent ? text.Value * 100 : text.Value;
        string digits = Math.Round(shown, text.Style.MaximumFractionDigits, MidpointRounding.AwayFromZero)
            .ToString(CultureInfo.InvariantCulture);
        return text.Style.IsPercent ? $"{digits}%" : digits;
    }

    /// The parts that say something, folded through the style's separator.
    private string Case(UtilityJoinedText text) {
        string separator = text.Style.SeparatorFormat
            ?? throw new InvalidOperationException($"Reads only separated joins, not {text.Style.Name}.");
        var parts = text.Parts.Select(Read).Where(part => part.Length > 0).ToList();
        return parts.Count == 0 ? "" : parts.Skip(1).Aggregate(parts[0], (joined, part) => Filled(separator, joined, part));
    }

    /// `template` in the catalog's English plural form for `count`, filled
    /// with `arguments`.
    private string Counted(string template, int count, params object[] arguments) {
        string category = count == 1 ? "one" : "other";
        string form = catalog.EnglishPlurals(template)?.GetValueOrDefault(category) ?? template;
        return Filled(form, arguments);
    }

    /// `template` with each `%@` or `%lld`, in turn or by its position, given
    /// the argument it stands for.
    private static string Filled(string template, params object[] arguments) {
        int next = 0;
        return Placeholder().Replace(template, match => {
            int index = match.Groups[1].Success ? int.Parse(match.Groups[1].Value, CultureInfo.InvariantCulture) - 1 : next++;
            return Convert.ToString(arguments[index], CultureInfo.InvariantCulture) ?? "";
        });
    }

    [GeneratedRegex(@"%(?:(\d+)\$)?(?:@|lld)")]
    private static partial Regex Placeholder();

    #endregion
}

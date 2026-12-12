using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// How a Settings slider names its value, as the Mac's
/// `OhmSettingSliderReadout` does: the text for a value, and the interval
/// the text changes at, its own fact, so a slider's readouts are listed once
/// for every interval along its range and a value the person is dragging
/// reads as the entry nearest it.
internal sealed class SettingsReadout {
    #region Static Variables

    /// The decimal places a listed value keeps, so an interval such as 0.01
    /// lands exactly rather than a hair off.
    private const int ListedDigits = 9;

    /// How near a value lies to a named stop and still reads as its name, as
    /// the Mac's `.percent(naming:)` readout allows.
    private const double NamedStopTolerance = 0.005;

    /// A plain percentage of a fraction, in whole percents, as the Mac's
    /// `.percent` readout writes it.
    internal static readonly SettingsReadout Percent = new(interval: 0.01, text: WholePercent);

    /// A length of time in steps of ten milliseconds whose zero is "Instant",
    /// as the Mac's `.milliseconds(zero: "Instant")` readout writes it.
    internal static readonly SettingsReadout Milliseconds = new(interval: 10,
        text: value => MillisecondsText(value, zero: SettingsLabel.Instant));

    /// A length of time whose zero is "Snap", as the Mac's Sidebar slide time
    /// writes it with `.milliseconds(zero: "Snap")`.
    internal static readonly SettingsReadout MillisecondsOrSnap = new(interval: 10,
        text: value => MillisecondsText(value, zero: SettingsLabel.Snap));

    /// A measurement in whole points, as the Mac's `.points` readout writes it.
    internal static readonly SettingsReadout Points = new(interval: 1, text: PointsText);

    /// A measurement in whole points whose zero is "Borderless", as the Mac's
    /// Window border writes it with `.points(zero: "Borderless")`.
    internal static readonly SettingsReadout PointsOrBorderless = new(interval: 1,
        text: value => value <= 0 ? new SettingsLabelText(SettingsLabel.Borderless) : PointsText(value));

    /// A percentage whose ends are "Off" and "Full", as the Mac's Dim Space
    /// colors in dark writes it with `.percent(zero: "Off", full: "Full")`.
    internal static readonly SettingsReadout PercentOffToFull = new(interval: 0.01,
        text: value => PercentNamingEnds(value, zero: SettingsLabel.Off, full: SettingsLabel.Full));

    /// A percentage whose ends are "None" and "Strong", as the Mac's fills,
    /// glow and border sliders write it.
    internal static readonly SettingsReadout PercentNoneToStrong = new(interval: 0.01,
        text: value => PercentNamingEnds(value, zero: SettingsLabel.NoneOfColor, full: SettingsLabel.Strong));

    /// A percentage whose ends are "Neutral" and "Accent", as the Mac's Hover
    /// tint writes it.
    internal static readonly SettingsReadout PercentNeutralToAccent = new(interval: 0.01,
        text: value => PercentNamingEnds(value, zero: SettingsLabel.Neutral, full: SettingsLabel.Accent));

    /// A tab size whose stops have names of their own, as the Mac's Tab size
    /// writes it with `.percent(naming:)`.
    internal static readonly SettingsReadout TabSize = new(interval: 0.01,
        text: value => PercentNamingStops(value, [
            (0.6, SettingsLabel.Thin), (0.8, SettingsLabel.Compact), (1, SettingsLabel.StandardSize),
            (1.2, SettingsLabel.Comfortable), (1.4, SettingsLabel.Large)
        ]));

    /// A percentage that reads "Opaque" all the way, as the Mac's Selected tab
    /// opacity writes it with `.percent(naming: [1: "Opaque"])`.
    internal static readonly SettingsReadout PercentOrOpaque = new(interval: 0.01,
        text: value => PercentNamingStops(value, [(1, SettingsLabel.Opaque)]));

    /// The sidebar's material at each position, as the Mac's Material slider
    /// names it.
    internal static readonly SettingsReadout Material = new(interval: 1,
        text: value => new SettingsSurfaceMaterialText(SurfaceMaterial.AtPosition(value)));

    #endregion

    #region Variables

    /// The difference between two values whose readouts differ.
    internal double Interval { get; }

    private readonly Func<double, SettingsText> text;

    #endregion

    #region Constructors

    private SettingsReadout(double interval, Func<double, SettingsText> text) {
        Interval = interval;
        this.text = text;
    }

    #endregion

    #region Actions - Reading

    /// The readout of every value from `minimum` to `maximum`, one interval
    /// apart.
    internal IReadOnlyList<SettingsText> Along(double minimum, double maximum) {
        int last = (int)Math.Round((maximum - minimum) / Interval, MidpointRounding.AwayFromZero);
        return [.. Enumerable.Range(0, last + 1).Select(index => text(Listed(minimum, maximum, index)))];
    }

    /// The readout of `value`: that of the listed value nearest it, between
    /// `minimum` and `maximum`, half an interval rounding up.
    internal SettingsText Of(double value, double minimum, double maximum) {
        double held = Math.Clamp(double.IsFinite(value) ? value : minimum, minimum, maximum);
        int index = (int)Math.Round((held - minimum) / Interval, MidpointRounding.AwayFromZero);
        return text(Listed(minimum, maximum, index));
    }

    /// The listed value `index` intervals above `minimum`.
    private double Listed(double minimum, double maximum, int index) =>
        Math.Min(Math.Round(minimum + (index * Interval), ListedDigits), maximum);

    #endregion

    #region Actions - Texts

    private static SettingsText WholePercent(double value) => new SettingsNumberText(value, NumberTextStyle.WholePercent);

    private static SettingsText PointsText(double value) =>
        new SettingsCountText(SettingsLabel.Points, (int)Math.Round(value, MidpointRounding.AwayFromZero));

    private static SettingsText MillisecondsText(double value, SettingsLabel zero) => value <= 0
        ? new SettingsLabelText(zero)
        : new SettingsCountText(SettingsLabel.Milliseconds, (int)Math.Round(value, MidpointRounding.AwayFromZero));

    /// A percentage that reads `zero` at none and `full` all the way.
    private static SettingsText PercentNamingEnds(double value, SettingsLabel zero, SettingsLabel full) {
        if (value <= 0) return new SettingsLabelText(zero);
        if (value >= 1) return new SettingsLabelText(full);
        return WholePercent(value);
    }

    /// A percentage that reads as the name of the stop it lies on, where it
    /// lies on one.
    private static SettingsText PercentNamingStops(double value, IReadOnlyList<(double Stop, SettingsLabel Name)> stops) =>
        stops.Where(stop => Math.Abs(stop.Stop - value) < NamedStopTolerance).Select(stop => stop.Name).FirstOrDefault() is { } name
            ? new SettingsLabelText(name)
            : WholePercent(value);

    #endregion
}

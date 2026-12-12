using System.Globalization;
using System.Text;

namespace OhmKernel.Contracts;

/// Bounds and filters the page-supplied text that Site Controls displays.
internal sealed class SiteControlDisplayText {
    #region Static Variables

    /// The longest title or host displayed by the panel.
    private const int MaximumRunes = 256;

    #endregion

    #region Actions - Display

    /// Keeps the beginning of a filtered title.
    internal static string From(string value) => Read(Filtered(value).Take(MaximumRunes));

    /// Keeps the end of a filtered host so its registrable part stays visible.
    internal static string FromHost(string value) => FromHost(value, MaximumRunes);

    /// Keeps the scheme and port while reserving the rest of the bound for the host.
    internal static string FromOrigin(SiteOrigin origin) {
        var available = Math.Max(1, MaximumRunes - (origin.DisplayName.Length - origin.Host.Length));
        var displayOrigin = new SiteOrigin(Scheme: origin.Scheme, Host: FromHost(origin.Host, available), Port: origin.Port);
        return From(displayOrigin.DisplayName);
    }

    /// Elides the beginning of a host when it exceeds the space available.
    private static string FromHost(string value, int available) {
        var end = Filtered(value).TakeLast(available + 1).ToArray();
        return end.Length > available ? "…" + Read(end.Skip(2)) : Read(end);
    }

    /// Drops controls, formatting characters and line or paragraph separators.
    private static IEnumerable<Rune> Filtered(string value) => value.Trim().EnumerateRunes().Where(rune =>
        Rune.GetUnicodeCategory(rune) is not (UnicodeCategory.Control or UnicodeCategory.Format
            or UnicodeCategory.LineSeparator or UnicodeCategory.ParagraphSeparator));

    /// Joins complete characters into the text shown by the interface.
    private static string Read(IEnumerable<Rune> runes) {
        var safe = new StringBuilder();
        foreach (var rune in runes) safe.Append(rune);
        return safe.ToString().Trim();
    }

    #endregion
}

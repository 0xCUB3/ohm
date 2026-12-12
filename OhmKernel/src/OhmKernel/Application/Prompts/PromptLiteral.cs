using System.Text;

using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// A value a page, a server, an engine or an extension supplied that a
/// question shows inside its words, each with the most of it the question
/// shows. Every such value becomes `PromptLiteralText` here and nowhere else:
/// its control characters and the characters that reverse or isolate the
/// direction of text go, so a value cannot break a sentence apart or make it
/// read as something else, and a value longer than its bound ends in an
/// ellipsis, so it cannot push the question's own words or buttons away. A
/// site's origin keeps `SiteOrigin.DisplayName`, and what the person wrote,
/// such as a Space's name, is shown as they wrote it.
internal sealed class PromptLiteral {
    #region Static Variables

    /// What the question shows where it cuts a value short.
    private const string Ellipsis = "…";

    /// The characters that set or isolate the direction of text: left-to-right
    /// and right-to-left marks and embeddings, overrides, isolates, and the
    /// Arabic letter mark.
    private static readonly IReadOnlySet<char> DirectionCharacters = new HashSet<char> {
        '‪', '‫', '‬', '‭', '‮', '⁦', '⁧', '⁨', '⁩', '‎', '‏', '؜'
    };

    /// The characters that separate lines or paragraphs without being
    /// control characters, which no value keeps: a value that keeps its line
    /// breaks keeps only `\n`.
    private static readonly IReadOnlySet<char> LineSeparators = new HashSet<char> { '\u2028', '\u2029' };

    /// What a script dialog's page wrote, which may run to a few paragraphs
    /// and keeps its line breaks, as the Mac's alert shows them.
    public static readonly PromptLiteral Message = new(name: "message", limit: 2000, keepsLineBreaks: true, keepsEnd: false);

    /// What a script dialog's page put in its text field, which the field
    /// shows on one line.
    public static readonly PromptLiteral FieldText = new(name: "fieldText", limit: 2000, keepsLineBreaks: false, keepsEnd: false);

    /// The realm a server named for its sign-in: a label, which a sentence
    /// shows in a line.
    public static readonly PromptLiteral Realm = new(name: "realm", limit: 128, keepsLineBreaks: false, keepsEnd: false);

    /// A server's host, with its port where it is not the scheme's default:
    /// a DNS name is at most 253 characters, and a port six more.
    public static readonly PromptLiteral Host = new(name: "host", limit: 260, keepsLineBreaks: false, keepsEnd: false);

    /// A site's origin as `SiteOrigin.DisplayName` shows it, bounded as a
    /// host is with its scheme besides. A long one keeps its end, where its
    /// registrable domain is, so it cannot pass for another site by what it
    /// shows first.
    public static readonly PromptLiteral Origin = new(name: "origin", limit: 280, keepsLineBreaks: false, keepsEnd: true);

    /// A download's file name, which file systems hold to 255 characters.
    public static readonly PromptLiteral Filename = new(name: "filename", limit: 255, keepsLineBreaks: false, keepsEnd: false);

    /// An extension's name from its manifest, which stores hold to a short
    /// title.
    public static readonly PromptLiteral ExtensionName = new(name: "extensionName", limit: 100, keepsLineBreaks: false, keepsEnd: false);

    /// An extension's summary from its manifest, a sentence or two.
    public static readonly PromptLiteral ExtensionSummary = new(name: "extensionSummary", limit: 500, keepsLineBreaks: false,
        keepsEnd: false);

    /// An extension's version from its manifest: dotted numbers, at most four
    /// of them, or a short name for them.
    public static readonly PromptLiteral ExtensionVersion = new(name: "extensionVersion", limit: 64, keepsLineBreaks: false,
        keepsEnd: false);

    /// One permission an extension asks for, as its engine words it.
    public static readonly PromptLiteral Permission = new(name: "permission", limit: 300, keepsLineBreaks: false, keepsEnd: false);

    /// The name of a Space offered as a copy destination.
    public static readonly PromptLiteral SpaceName = new(name: "spaceName", limit: 100, keepsLineBreaks: false, keepsEnd: false);

    /// The whole origin the Windows permission panel wraps. The three
    /// characters in "://" and the six in the longest port suffix fit as well.
    public static readonly PromptLiteral FullPermissionOrigin = new(name: "fullPermissionOrigin",
        limit: SiteOrigin.MaximumSchemeLength + 3 + SiteOrigin.MaximumHostLength + 6,
        keepsLineBreaks: false, keepsEnd: true);

    /// Every kind of value a question shows.
    public static IReadOnlyList<PromptLiteral> All { get; } =
        [Message, FieldText, Realm, Host, Origin, Filename, ExtensionName, ExtensionSummary, ExtensionVersion, Permission, SpaceName, FullPermissionOrigin];

    #endregion

    #region Variables

    /// The value's stable name.
    public string Name { get; }

    /// The most characters of the value a question shows, its ellipsis
    /// included.
    public int Limit { get; }

    /// Whether the value keeps its line breaks, as a page's message does.
    private readonly bool keepsLineBreaks;

    /// Whether a value cut short keeps its end rather than its start.
    private readonly bool keepsEnd;

    #endregion

    #region Constructors

    private PromptLiteral(string name, int limit, bool keepsLineBreaks, bool keepsEnd) {
        Name = name;
        Limit = limit;
        this.keepsLineBreaks = keepsLineBreaks;
        this.keepsEnd = keepsEnd;
    }

    #endregion

    #region Actions - Text

    /// `value` as a question shows it.
    public PromptText Text(string value) => new PromptLiteralText(Shown(value));

    /// `value` without its control, direction and line-separator characters,
    /// and cut to the bound with an ellipsis, at its end or, for a value that
    /// keeps its end, at its start, never between the halves of a character.
    public string Shown(string value) {
        ArgumentNullException.ThrowIfNull(value);
        var kept = new StringBuilder(Math.Min(value.Length, Limit));
        foreach (var character in value.Replace("\r\n", "\n", StringComparison.Ordinal))
            if (Keeps(character)) kept.Append(character);
        if (kept.Length <= Limit) return kept.ToString();
        var shown = Limit - Ellipsis.Length;
        if (keepsEnd) {
            var start = kept.Length - shown;
            if (char.IsLowSurrogate(kept[start])) start++;
            return Ellipsis + kept.ToString(start, kept.Length - start);
        }
        if (char.IsHighSurrogate(kept[shown - 1])) shown--;
        return kept.ToString(0, shown) + Ellipsis;
    }

    /// Whether the value keeps `character`.
    private bool Keeps(char character) =>
        !DirectionCharacters.Contains(character) && !LineSeparators.Contains(character)
        && (!char.IsControl(character) || keepsLineBreaks && character == '\n');

    #endregion
}

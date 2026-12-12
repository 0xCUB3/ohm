/**
 * A punctuation key as Windows names it on the US layout: the character the
 * core keeps a shortcut under, the virtual-key code Chromium's accelerators
 * match, so a key reads as it does in other browsers, and the physical key a
 * press reports in `KeyboardEvent.code`. Letters and digits are their own
 * code and need none of this.
 */
export class PunctuationKey {
    // #region Static Variables

    public static readonly equal = new PunctuationKey("=", 0xbb, "Equal");
    /** Plus is typed with Shift on the key that types =, so it presses that key. */
    public static readonly plus = new PunctuationKey("+", 0xbb, null);
    public static readonly minus = new PunctuationKey("-", 0xbd, "Minus");
    public static readonly comma = new PunctuationKey(",", 0xbc, "Comma");
    public static readonly period = new PunctuationKey(".", 0xbe, "Period");
    public static readonly slash = new PunctuationKey("/", 0xbf, "Slash");
    public static readonly semicolon = new PunctuationKey(";", 0xba, "Semicolon");
    public static readonly quote = new PunctuationKey("'", 0xde, "Quote");
    public static readonly backquote = new PunctuationKey("`", 0xc0, "Backquote");
    public static readonly bracketLeft = new PunctuationKey("[", 0xdb, "BracketLeft");
    public static readonly bracketRight = new PunctuationKey("]", 0xdd, "BracketRight");
    public static readonly backslash = new PunctuationKey("\\", 0xdc, "Backslash");

    public static readonly all: readonly PunctuationKey[] = [
        PunctuationKey.equal,
        PunctuationKey.plus,
        PunctuationKey.minus,
        PunctuationKey.comma,
        PunctuationKey.period,
        PunctuationKey.slash,
        PunctuationKey.semicolon,
        PunctuationKey.quote,
        PunctuationKey.backquote,
        PunctuationKey.bracketLeft,
        PunctuationKey.bracketRight,
        PunctuationKey.backslash,
    ];

    // #endregion

    // #region Variables

    /** The character the core keeps the key under. */
    public readonly character: string;

    /** The Windows virtual-key code that presses the key. */
    public readonly code: number;

    /** The physical key a press reports, or null for a character typed on another's key. */
    private readonly physicalKey: string | null;

    // #endregion

    // #region Constructors

    private constructor(character: string, code: number, physicalKey: string | null) {
        this.character = character;
        this.code = code;
        this.physicalKey = physicalKey;
    }

    // #endregion

    // #region Actions - Lookup

    /** The key a shortcut keeps as `character`. */
    public static named(character: string): PunctuationKey | undefined {
        return PunctuationKey.all.find((candidate) => candidate.character === character);
    }

    /**
     * The key `event` presses: by its physical key, or by its key code for a
     * press some keyboards and remote sessions send without one.
     */
    public static pressedBy(event: KeyboardEvent): PunctuationKey | undefined {
        return PunctuationKey.all.find((candidate) =>
            event.code
                ? candidate.physicalKey === event.code
                : candidate.physicalKey !== null && candidate.code === event.keyCode,
        );
    }

    // #endregion
}

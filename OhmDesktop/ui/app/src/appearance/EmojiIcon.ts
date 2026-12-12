import { TabIconMode } from "@ohm/contracts";

/**
 * An emoji chosen as an icon, which a Space's, folder's or tab's symbol
 * spells as the core's `TabIconMode.emojiPrefix` and the emoji, as the core's
 * `EmojiIcon` reads it: the first character after the prefix, once trimmed.
 */
export class EmojiIcon {
    // #region Static Variables

    /** Splits text into the characters a person sees, each of which can be several code points. */
    private static readonly characters = new Intl.Segmenter(undefined, { granularity: "grapheme" });

    // #endregion

    // #region Variables

    /** The emoji: one character as a person sees it. */
    public readonly emoji: string;

    // #endregion

    // #region Constructors

    private constructor(emoji: string) {
        this.emoji = emoji;
    }

    // #endregion

    // #region Actions - Reading

    /** The emoji `symbol` spells, or null when it is a symbol name rather than an emoji. */
    public static parse(symbol: string): EmojiIcon | null {
        const prefix = TabIconMode.emojiPrefix;
        if (!symbol.startsWith(prefix)) return null;
        const [first] = EmojiIcon.characters.segment(symbol.slice(prefix.length).trim());
        return first ? new EmojiIcon(first.segment) : null;
    }

    /** The emoji `symbol` carries, if it is one rather than a symbol name. */
    public static emojiOf(symbol: string): string | null {
        return EmojiIcon.parse(symbol)?.emoji ?? null;
    }

    // #endregion
}

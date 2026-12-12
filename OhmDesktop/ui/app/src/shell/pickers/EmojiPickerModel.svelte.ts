import { untrack } from "svelte";

// #region Types

/** The icon and actions of the item this picker edits. */
export interface EmojiPickerProps {
    readonly title: string;
    readonly current: string | null;
    readonly resetTitle: string | null;
    onChoose(emoji: string): void;
    onReset(): void;
}

// #endregion

/** Edits the item's emoji, the Windows counterpart of BrowserIconCustomizationPresentation. */
export class EmojiPickerModel {
    // #region Static Variables

    /** Frequent choices, in the order the picker draws them. */
    public static readonly common: readonly string[] = [
        "⭐",
        "❤️",
        "🔥",
        "✅",
        "📌",
        "📁",
        "📚",
        "📝",
        "💼",
        "🏠",
        "🎵",
        "🎮",
        "🛒",
        "✈️",
        "🍔",
        "☕",
        "💡",
        "🧪",
        "🛠️",
        "📈",
        "🎨",
        "📷",
        "🌱",
        "🐶",
    ];

    private static readonly emoji = /\p{Extended_Pictographic}|^\p{Regional_Indicator}{2}$|^[0-9#*]\uFE0F?\u20E3$/u;

    // #endregion

    // #region Variables

    private readonly item: EmojiPickerProps;

    /** The field the Windows emoji panel types into. */
    public field: HTMLInputElement | undefined;

    /** The initial contents of the emoji input. */
    public get value(): string {
        return this.item.current ?? "";
    }

    // #endregion

    // #region Constructors

    /** Opens a picker to change this item's icon. */
    public constructor(item: EmojiPickerProps) {
        this.item = item;
        this.field = undefined;
        $effect(() => untrack(() => this.field?.focus()));
    }

    // #endregion

    // #region Actions - Choosing

    /** Whether the item already wears this emoji. */
    public isChosen(emoji: string): boolean {
        return emoji === this.item.current;
    }

    /** Applies the emoji and leaves dismissal to the item that presented the picker. */
    public choose(emoji: string): void {
        this.item.onChoose(emoji);
    }

    /** Takes one pictograph, flag, or keycap from the text inserted in the input. */
    public type(text: string): void {
        const segments = new Intl.Segmenter(undefined, { granularity: "grapheme" }).segment(text.trim());
        for (const { segment } of segments) {
            if (!EmojiPickerModel.emoji.test(segment)) continue;
            this.choose(segment);
            return;
        }
    }

    /** Returns to the item's original icon. */
    public reset(): void {
        this.item.onReset();
    }

    // #endregion
}

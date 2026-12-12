import { ShortcutSpecialKey } from "@ohm/contracts";

/**
 * How Windows and the DOM name each of the core's special keys: its Windows
 * virtual-key code, which Chromium's accelerators match, how Windows writes
 * it in a shortcut, and the `KeyboardEvent.key` that presses it. The core's
 * `ShortcutSpecialKey` is the key itself; this is the one place the interface
 * pairs it with what only Windows knows.
 */
export class SpecialKey {
    // #region Static Variables

    public static readonly tab = new SpecialKey(ShortcutSpecialKey.tab, 0x09, "Tab", "Tab");
    public static readonly leftArrow = new SpecialKey(ShortcutSpecialKey.leftArrow, 0x25, "Left Arrow", "ArrowLeft");
    public static readonly rightArrow = new SpecialKey(
        ShortcutSpecialKey.rightArrow,
        0x27,
        "Right Arrow",
        "ArrowRight",
    );
    public static readonly upArrow = new SpecialKey(ShortcutSpecialKey.upArrow, 0x26, "Up Arrow", "ArrowUp");
    public static readonly downArrow = new SpecialKey(ShortcutSpecialKey.downArrow, 0x28, "Down Arrow", "ArrowDown");
    public static readonly escape = new SpecialKey(ShortcutSpecialKey.escape, 0x1b, "Esc", "Escape");
    public static readonly returnKey = new SpecialKey(ShortcutSpecialKey.returnKey, 0x0d, "Enter", "Enter");
    public static readonly delete = new SpecialKey(ShortcutSpecialKey.delete, 0x08, "Backspace", "Backspace");
    public static readonly forwardDelete = new SpecialKey(ShortcutSpecialKey.forwardDelete, 0x2e, "Delete", "Delete");
    public static readonly home = new SpecialKey(ShortcutSpecialKey.home, 0x24, "Home", "Home");
    public static readonly end = new SpecialKey(ShortcutSpecialKey.end, 0x23, "End", "End");
    public static readonly pageUp = new SpecialKey(ShortcutSpecialKey.pageUp, 0x21, "Page Up", "PageUp");
    public static readonly pageDown = new SpecialKey(ShortcutSpecialKey.pageDown, 0x22, "Page Down", "PageDown");
    public static readonly space = new SpecialKey(ShortcutSpecialKey.space, 0x20, "Space", " ");

    /** F1 to F20, whose codes follow one another from F1's, each named and written by its number. */
    private static readonly functionKeys: readonly SpecialKey[] = ShortcutSpecialKey.all
        .filter((key) => key.functionKeyNumber !== null)
        .map((key) => {
            const label = `F${key.functionKeyNumber}`;
            return new SpecialKey(key, 0x6f + (key.functionKeyNumber ?? 0), label, label);
        });

    public static readonly all: readonly SpecialKey[] = [
        SpecialKey.tab,
        SpecialKey.leftArrow,
        SpecialKey.rightArrow,
        SpecialKey.upArrow,
        SpecialKey.downArrow,
        SpecialKey.escape,
        SpecialKey.returnKey,
        SpecialKey.delete,
        SpecialKey.forwardDelete,
        SpecialKey.home,
        SpecialKey.end,
        SpecialKey.pageUp,
        SpecialKey.pageDown,
        SpecialKey.space,
        ...SpecialKey.functionKeys,
    ];

    // #endregion

    // #region Variables

    /** The core's key, whose name a shortcut keeps. */
    public readonly key: ShortcutSpecialKey;

    /** The Windows virtual-key code that presses the key. */
    public readonly code: number;

    /** How Windows writes the key in a shortcut, such as Page Up. */
    public readonly title: string;

    /** The `KeyboardEvent.key` a press of the key reports. */
    public readonly domKey: string;

    // #endregion

    // #region Constructors

    private constructor(key: ShortcutSpecialKey, code: number, title: string, domKey: string) {
        this.key = key;
        this.code = code;
        this.title = title;
        this.domKey = domKey;
    }

    // #endregion

    // #region Actions - Lookup

    /** The key a shortcut names by the core's name for it. */
    public static named(name: string): SpecialKey | undefined {
        return SpecialKey.all.find((candidate) => candidate.key.name === name);
    }

    /** The key `event` presses, or none for a key that is not special. */
    public static pressedBy(event: KeyboardEvent): SpecialKey | undefined {
        return SpecialKey.all.find((candidate) => candidate.matches(event));
    }

    /** Whether `event` presses this key. */
    public matches(event: KeyboardEvent): boolean {
        return event.key === this.domKey;
    }

    // #endregion
}

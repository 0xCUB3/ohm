import { type KeyCombination, ShortcutModifiers } from "@ohm/contracts";

import { PunctuationKey } from "./PunctuationKey";
import { SpecialKey } from "./SpecialKey";

/**
 * The keys of one of the core's shortcuts as Windows presses and writes them:
 * Command is Ctrl, the platform's shortcut key, Option is Alt, and Control is
 * the Windows key, whose shortcuts are the system's and never bound. It
 * matches a key press against them, and reads the keys a press makes, as a
 * shortcut being recorded takes them.
 */
export class ShortcutKeys {
    // #region Static Variables

    /** The letter and digit keys, which are their own virtual-key code. */
    private static readonly ownCodeKey = /^[A-Z0-9]$/;

    // #endregion

    // #region Variables

    public readonly keys: KeyCombination;

    /** The virtual-key code the keys press, or null for a key Windows has no code for. */
    public readonly code: number | null;

    /** How Windows writes the keys, such as Ctrl+Shift+T. */
    public get text(): string {
        const parts: string[] = [];
        if (this.holds(ShortcutModifiers.Command)) parts.push("Ctrl");
        if (this.holds(ShortcutModifiers.Option)) parts.push("Alt");
        if (this.holds(ShortcutModifiers.Shift)) parts.push("Shift");
        parts.push(
            this.keys.isSpecialKey
                ? (SpecialKey.named(this.keys.key)?.title ?? this.keys.key)
                : this.keys.key.toUpperCase(),
        );
        return parts.join("+");
    }

    /** Whether the keys hold the Windows key, which makes them the system's: a window binds none of them. */
    public get belongToSystem(): boolean {
        return this.holds(ShortcutModifiers.Control);
    }

    /** Whether Ctrl is held. */
    public get control(): boolean {
        return this.holds(ShortcutModifiers.Command);
    }

    public get shift(): boolean {
        return this.holds(ShortcutModifiers.Shift);
    }

    /** Whether Alt is held. */
    public get alt(): boolean {
        return this.holds(ShortcutModifiers.Option);
    }

    /** Whether the keys hold a modifier at all, which a held-key switcher needs to know when they are let go. */
    public get holdsModifier(): boolean {
        return this.control || this.shift || this.alt;
    }

    // #endregion

    // #region Constructors

    public constructor(keys: KeyCombination) {
        this.keys = keys;
        this.code = ShortcutKeys.codeOf(keys);
    }

    // #endregion

    // #region Actions - Writing

    /** How a menu writes `keys` beside its row, as Windows writes them; nothing for no keys or the system's own. */
    public static menuText(keys: KeyCombination | null): string | null {
        if (!keys) return null;
        const shortcut = new ShortcutKeys(keys);
        return shortcut.belongToSystem ? null : shortcut.text;
    }

    /** The ARIA spelling of accelerator keys, kept separate from their Windows display text. */
    public static accessibilityText(keys: KeyCombination | null): string | undefined {
        if (!keys) return undefined;
        const shortcut = new ShortcutKeys(keys);
        if (shortcut.belongToSystem) return undefined;
        const parts: string[] = [];
        if (shortcut.control) parts.push("Control");
        if (shortcut.alt) parts.push("Alt");
        if (shortcut.shift) parts.push("Shift");
        const special = keys.isSpecialKey ? SpecialKey.named(keys.key) : undefined;
        parts.push(special === SpecialKey.space ? "Space" : (special?.domKey ?? keys.key.toUpperCase()));
        return parts.join("+");
    }

    /**
     * The keys of the virtual-key `code` with Ctrl, Shift and Alt as held, as
     * Chromium names a row's accelerator, or null for a key the core names
     * none for.
     */
    public static ofCode(code: number, control: boolean, shift: boolean, alt: boolean): ShortcutKeys | null {
        const key = ShortcutKeys.keyOfCode(code);
        if (key === null) return null;
        let modifiers = 0;
        if (control) modifiers |= ShortcutModifiers.Command;
        if (alt) modifiers |= ShortcutModifiers.Option;
        if (shift) modifiers |= ShortcutModifiers.Shift;
        return new ShortcutKeys({ ...key, modifiers });
    }

    // #endregion

    // #region Actions - Matching

    /** Whether `event` presses exactly these keys. */
    public matches(event: KeyboardEvent): boolean {
        return (
            this.code !== null &&
            !this.belongToSystem &&
            this.code === event.keyCode &&
            this.control === event.ctrlKey &&
            this.shift === event.shiftKey &&
            this.alt === event.altKey &&
            !event.metaKey
        );
    }

    /**
     * The keys `event` makes, as the core keeps a shortcut, or null for a key
     * alone that makes none, such as a modifier going down.
     */
    public static pressed(event: KeyboardEvent): KeyCombination | null {
        const key = ShortcutKeys.keyOf(event);
        if (key === null) return null;
        let modifiers = 0;
        if (event.ctrlKey) modifiers |= ShortcutModifiers.Command;
        if (event.altKey) modifiers |= ShortcutModifiers.Option;
        if (event.shiftKey) modifiers |= ShortcutModifiers.Shift;
        if (event.metaKey) modifiers |= ShortcutModifiers.Control;
        return { ...key, modifiers };
    }

    private holds(modifier: ShortcutModifiers): boolean {
        return (this.keys.modifiers & modifier) !== 0;
    }

    private static keyOfCode(code: number): Omit<KeyCombination, "modifiers"> | null {
        const special = SpecialKey.all.find((candidate) => candidate.code === code);
        if (special) return { key: special.key.name, isSpecialKey: true };
        const character = String.fromCharCode(code);
        if (ShortcutKeys.ownCodeKey.test(character)) return { key: character.toLowerCase(), isSpecialKey: false };
        const punctuation = PunctuationKey.all.find((candidate) => candidate.code === code);
        return punctuation ? { key: punctuation.character, isSpecialKey: false } : null;
    }

    private static codeOf(keys: KeyCombination): number | null {
        if (keys.isSpecialKey) return SpecialKey.named(keys.key)?.code ?? null;
        const character = keys.key.toUpperCase();
        if (ShortcutKeys.ownCodeKey.test(character)) return character.charCodeAt(0);
        return PunctuationKey.named(keys.key)?.code ?? null;
    }

    /**
     * The key `event` presses, by its name for a special key and otherwise by
     * the physical key, so a layout that types another character still names
     * the key the core keeps; a press that names no physical key, as some
     * keyboards and remote sessions send, goes by its key code.
     */
    private static keyOf(event: KeyboardEvent): Omit<KeyCombination, "modifiers"> | null {
        const special = SpecialKey.pressedBy(event);
        if (special) return { key: special.key.name, isSpecialKey: true };
        const typed = ShortcutKeys.letterOrDigit(event);
        if (typed !== null) return { key: typed, isSpecialKey: false };
        const punctuation = PunctuationKey.pressedBy(event);
        return punctuation ? { key: punctuation.character, isSpecialKey: false } : null;
    }

    private static letterOrDigit(event: KeyboardEvent): string | null {
        const physical = /^(?:Key([A-Z])|Digit(\d))$/.exec(event.code);
        if (physical) return (physical[1] ?? physical[2]).toLowerCase();
        if (event.code) return null;
        const character = String.fromCharCode(event.keyCode);
        return ShortcutKeys.ownCodeKey.test(character) ? character.toLowerCase() : null;
    }

    // #endregion
}

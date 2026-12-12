import { ShortcutModifiers } from "@ohm/contracts";

/**
 * The modifier keys held in the window now, as the Mac reads the event's
 * modifier flags at any moment: kept current from the window's key and
 * pointer events, and let go when the window loses or regains the focus,
 * since a key let go elsewhere never reaches it. The command palette reads
 * it as it opens, a moment after the keys that opened it, so it knows a
 * modifier is already held; Clear beside the open tabs reads Alt.
 */
export class HeldModifiers {
    // #region Variables

    private controlHeld = $state(false);
    private shiftHeld = $state(false);
    private altHeld = $state(false);
    private metaHeld = $state(false);

    /** Whether Ctrl is held. */
    public get control(): boolean {
        return this.controlHeld;
    }

    public get shift(): boolean {
        return this.shiftHeld;
    }

    /** Whether Alt is held. */
    public get alt(): boolean {
        return this.altHeld;
    }

    /** The opening mask in the core's platform-neutral shortcut vocabulary. */
    public get mask(): ShortcutModifiers {
        return (
            (this.control ? ShortcutModifiers.Command : ShortcutModifiers.None) |
            (this.shift ? ShortcutModifiers.Shift : ShortcutModifiers.None) |
            (this.alt ? ShortcutModifiers.Option : ShortcutModifiers.None) |
            (this.metaHeld ? ShortcutModifiers.Control : ShortcutModifiers.None)
        );
    }

    // #endregion

    // #region Constructors

    /** Follows the window's events for as long as the component that makes it stays. */
    public constructor() {
        $effect(() => this.follow());
    }

    // #endregion

    // #region Actions - Following

    private follow(): () => void {
        const read = (event: KeyboardEvent | PointerEvent): void => this.read(event);
        const letGo = (): void => this.letGo();
        window.addEventListener("keydown", read, true);
        window.addEventListener("keyup", read, true);
        window.addEventListener("pointermove", read, true);
        window.addEventListener("pointerdown", read, true);
        window.addEventListener("blur", letGo);
        window.addEventListener("focus", letGo);
        return () => {
            window.removeEventListener("keydown", read, true);
            window.removeEventListener("keyup", read, true);
            window.removeEventListener("pointermove", read, true);
            window.removeEventListener("pointerdown", read, true);
            window.removeEventListener("blur", letGo);
            window.removeEventListener("focus", letGo);
        };
    }

    private read(event: KeyboardEvent | PointerEvent): void {
        this.controlHeld = event.ctrlKey;
        this.shiftHeld = event.shiftKey;
        this.altHeld = event.altKey;
        this.metaHeld = event.metaKey;
    }

    private letGo(): void {
        this.controlHeld = false;
        this.shiftHeld = false;
        this.altHeld = false;
        this.metaHeld = false;
    }

    // #endregion
}

import { SpecialKey } from "../../core/SpecialKey";
import type { ElementPicker } from "./ElementPicker.svelte";

/**
 * The keys the element picker's bar answers while it has the keyboard, as
 * the Mac's bar does: Escape cancels, and Return blocks what is picked
 * unless a button has the keyboard, which Return presses instead.
 */
export class ElementPickerKeys {
    // #region Variables

    private readonly picker: ElementPicker;

    // #endregion

    // #region Constructors

    public constructor(picker: ElementPicker) {
        this.picker = picker;
    }

    // #endregion

    // #region Actions - Keys

    public keyDown(event: KeyboardEvent): void {
        if (event.isComposing) return;
        if (SpecialKey.escape.matches(event)) {
            event.preventDefault();
            this.picker.cancel();
            return;
        }
        if (!SpecialKey.returnKey.matches(event) || event.target instanceof HTMLButtonElement) return;
        event.preventDefault();
        this.picker.block();
    }

    // #endregion
}

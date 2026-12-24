import { SpecialKey } from "../../core/SpecialKey";
import type { ElementPicker } from "./ElementPicker.svelte";

/**
 * The key the element picker's bar answers while it has the keyboard, as
 * the Mac's bar does: Escape stops, keeping what was hidden.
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
        if (!SpecialKey.escape.matches(event)) return;
        event.preventDefault();
        this.picker.finish();
    }

    // #endregion
}

import type { WindowFocus } from "@ohm/core-client";

/** Whether this window's document has the person's focus: each window is its own document. */
export class DocumentFocus implements WindowFocus {
    // #region Variables

    public get isFocused(): boolean {
        return document.hasFocus();
    }

    // #endregion
}

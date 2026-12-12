import { ShellPageMenuRole, type ShellPageMenuRow } from "@ohm/core-client";

import { ShortcutKeys } from "../../core/ShortcutKeys";

/**
 * One of the rows a page's engine puts in the page's context menu, as the
 * window draws it among Ohm's: Chromium's title and keys, and the symbol of
 * the row Ohm knows it as, or the one a row Ohm knows nothing of wears.
 */
export class EnginePageMenuRow {
    // #region Variables

    /** The row as the shell sent it. */
    public readonly row: ShellPageMenuRow;

    /** How Windows writes the row's keys, or null for a row without any. */
    public readonly keys: string | null;
    public readonly keyShortcuts: string | undefined;

    /** What the row is called, as Chromium calls it. */
    public get title(): string {
        return this.row.title;
    }

    /** The symbol the row wears. */
    public get symbol(): string {
        return this.row.role?.symbol ?? ShellPageMenuRole.unknownSymbol;
    }

    /** Whether the row can be chosen now, or its submenu opened. */
    public get isEnabled(): boolean {
        return this.row.enabled;
    }

    /** Whether the row is on, for one that shows it. */
    public get isChecked(): boolean {
        return this.row.checked;
    }

    // #endregion

    // #region Constructors

    public constructor(row: ShellPageMenuRow) {
        this.row = row;
        const keys = row.keys
            ? ShortcutKeys.ofCode(row.keys.key, row.keys.control, row.keys.shift, row.keys.alt)
            : null;
        this.keys = keys ? ShortcutKeys.menuText(keys.keys) : null;
        this.keyShortcuts = ShortcutKeys.accessibilityText(keys?.keys ?? null);
    }

    // #endregion
}

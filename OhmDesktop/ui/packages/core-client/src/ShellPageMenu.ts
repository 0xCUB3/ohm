import { ShellMenuSource } from "./ShellMenuSource";
import type {
    ShellPageMenuParams,
    ShellPageMenuParamsPayload,
    ShellPageMenuRow,
    ShellPageMenuRowPayload,
} from "./ShellModels";
import { ShellPageMediaType } from "./ShellPageMediaType";
import { ShellPageMenuRole } from "./ShellPageMenuRole";
import { ShellPageMenuRowKind } from "./ShellPageMenuRowKind";

/**
 * Chromium's context menu for `page`, a page this window shows, which the
 * shell hands the window to draw with Ohm's rows around Chromium's, as the
 * Mac's `BrowserPageContextMenu` does (`ohmPageMenu`). The window answers
 * it with `ShellTransport.pageMenu`; the page opens no other menu until then.
 */
export class ShellPageMenu {
    // #region Variables

    /** The menu's token, which `pageMenu` answers it by. */
    public readonly token: number;

    /** The page the menu was opened on. */
    public readonly page: string;

    /** What the menu was opened on, and where. */
    public readonly params: ShellPageMenuParams;

    /** Chromium's rows, in its order. */
    public readonly rows: readonly ShellPageMenuRow[];

    // #endregion

    // #region Constructors

    private constructor(token: number, page: string, params: ShellPageMenuParams, rows: readonly ShellPageMenuRow[]) {
        this.token = token;
        this.page = page;
        this.params = params;
        this.rows = rows;
    }

    // #endregion

    // #region Actions - Reading

    /** Reads the menu the shell sent, decoding each of its spellings once. */
    public static read(
        token: number,
        page: string,
        params: ShellPageMenuParamsPayload,
        items: readonly ShellPageMenuRowPayload[],
    ): ShellPageMenu {
        return new ShellPageMenu(
            token,
            page,
            {
                ...params,
                source: ShellMenuSource.named(params.source),
                mediaType: ShellPageMediaType.named(params.mediaType),
            },
            items.map((item) => ShellPageMenu.readRow(item)),
        );
    }

    private static readRow(row: ShellPageMenuRowPayload): ShellPageMenuRow {
        return {
            token: row.token,
            commandId: row.commandId,
            kind: ShellPageMenuRowKind.named(row.kind),
            title: row.title ?? "",
            enabled: row.enabled ?? false,
            checked: row.checked ?? false,
            keys: row.keys ?? null,
            role: ShellPageMenuRole.named(row.role),
            submenu: (row.submenu ?? []).map((item) => ShellPageMenu.readRow(item)),
        };
    }

    // #endregion
}

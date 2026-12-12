import { type PageContentMenuAnswer, PreparedCopiedLink } from "@ohm/contracts";
import { type ShellPageMenu, ShellPageMenuRole, type ShellPageMenuRow, type ShellTransport } from "@ohm/core-client";

import type { Session } from "../../Session";
import type { WindowClipboard } from "../../WindowClipboard";
import type { CoreMenuPresenter } from "./CoreMenuPresenter";
import { EngineMenuRowShape } from "./EngineMenuRowShape";
import { EnginePageMenuRow } from "./EnginePageMenuRow";
import type { MenuLine } from "./MenuLine";

/**
 * One context menu a page's engine handed the window (`ShellPageMenu`), as
 * the Mac's `BrowserPageContextMenu` fills the engine's menu: Ohm's rows the
 * core answered (`PageContentMenu`) ahead of the engine's, led by the engine's
 * row that opens the link in a new tab, and Ohm's rows for the page after
 * them, each group set off by a line. The engine's rows run in the engine,
 * except one that copies an address, which leaves Ohm through Super Copy.
 * The engine hears the menu's end once: the row of its own the person chose,
 * or none.
 */
export class EnginePageMenu {
    // #region Variables

    private readonly session: Session;
    private readonly shell: ShellTransport;
    private readonly presenter: CoreMenuPresenter;
    private readonly clipboard: WindowClipboard;

    /** The menu the engine handed over. */
    public readonly menu: ShellPageMenu;

    /** Whether the engine has heard how the menu ended. */
    private answered = false;

    // #endregion

    // #region Constructors

    public constructor(
        session: Session,
        shell: ShellTransport,
        presenter: CoreMenuPresenter,
        clipboard: WindowClipboard,
        menu: ShellPageMenu,
    ) {
        this.session = session;
        this.shell = shell;
        this.presenter = presenter;
        this.clipboard = clipboard;
        this.menu = menu;
    }

    // #endregion

    // #region Actions - Lines

    /** The menu's lines around Ohm's rows `ohm`, in the Mac's order. */
    public lines(ohm: PageContentMenuAnswer): MenuLine[] {
        const newTab = ohm.leadsWithNewTab
            ? this.menu.rows.find((row) => row.role === ShellPageMenuRole.openLinkInNewTab)
            : undefined;
        const groups = [
            [...(newTab ? this.linesOf([newTab]) : []), ...this.presenter.linesOf(ohm.leading)],
            this.linesOf(this.menu.rows.filter((row) => row !== newTab)),
            this.presenter.linesOf(ohm.trailing),
        ].filter((group) => group.length > 0);
        return groups.flatMap((group, index) => (index > 0 ? [EngineMenuRowShape.divider(), ...group] : group));
    }

    /**
     * The lines of the engine's `rows`, without a separator leading them,
     * ending them or following another, as one left where the shell left
     * out the rows between two.
     */
    public linesOf(rows: readonly ShellPageMenuRow[]): MenuLine[] {
        const kept = rows.filter(
            (row, index) => !row.kind.isSeparator || (index > 0 && !rows[index - 1].kind.isSeparator),
        );
        while (kept.at(-1)?.kind.isSeparator) kept.pop();
        return kept.map((row) => EngineMenuRowShape.of(row.kind).line(new EnginePageMenuRow(row), this));
    }

    // #endregion

    // #region Actions - Answering

    /**
     * The person chose `row`, one of the engine's: the engine runs it, or,
     * for a row that copies an address, closes its menu while Ohm copies
     * the address as Super Copy leaves it.
     */
    public choose(row: EnginePageMenuRow): void {
        const copies = row.row.role?.copies;
        if (!copies) {
            this.answer(row.row.token);
            return;
        }
        this.answer(null);
        const url = copies(this.menu.params);
        if (url.length === 0) return;
        void this.session.core
            .query(PreparedCopiedLink({ url, title: null }))
            .then((link) => this.clipboard.copyLinks([link]))
            .catch(() => undefined);
    }

    /** The menu has gone: the engine hears it ended without a row of its own, unless it heard of one. */
    public finish(): void {
        this.answer(null);
    }

    private answer(choice: string | null): void {
        if (this.answered) return;
        this.answered = true;
        void this.shell.pageMenu(this.menu.token, choice).catch(() => undefined);
    }

    // #endregion
}

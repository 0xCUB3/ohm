import { untrack } from "svelte";

import { PageContentMenu, type PageContentMenuAnswer } from "@ohm/contracts";
import type { ShellPageMenu, ShellTransport } from "@ohm/core-client";

import type { Session } from "../../Session";
import type { WindowClipboard } from "../../WindowClipboard";
import type { CoreMenuPresenter } from "./CoreMenuPresenter";
import { EnginePageMenu } from "./EnginePageMenu";

/**
 * The context menus of the pages a window shows, which Ohm's Chromium
 * hands the window to draw (`ohmPageMenu`) rather than drawing its own, as
 * the Mac's pages put Ohm's rows in their engine's menu: each opens where
 * the person asked for it, on the window's one menu layer, with Ohm's rows
 * the core answers around the engine's. A window with no shell, as in a
 * development browser, hears of none.
 */
export class WindowPageMenus {
    // #region Static Variables

    /** Ohm's rows where the core can't answer, which leaves the engine's own. */
    private static readonly noRows: PageContentMenuAnswer = { leading: [], trailing: [], leadsWithNewTab: false };

    // #endregion

    // #region Variables

    private readonly session: Session;
    private readonly presenter: CoreMenuPresenter;
    private readonly clipboard: WindowClipboard;

    // #endregion

    // #region Constructors

    public constructor(session: Session, presenter: CoreMenuPresenter, clipboard: WindowClipboard) {
        this.session = session;
        this.presenter = presenter;
        this.clipboard = clipboard;
        $effect(() => {
            const shell = this.session.shell;
            if (shell) return untrack(() => this.listen(shell));
        });
    }

    // #endregion

    // #region Actions - Presenting

    /** Hears the page menus the shell hands this window while it stays; answers the call that stops. */
    private listen(shell: ShellTransport): () => void {
        const lifetime = new AbortController();
        shell.onPageMenu = (menu): void => void this.present(shell, menu, lifetime.signal);
        return (): void => {
            lifetime.abort();
            shell.onPageMenu = undefined;
        };
    }

    /** Shows `menu` with Ohm's rows, and tells the engine how it ended once it has gone. */
    private async present(shell: ShellTransport, menu: ShellPageMenu, signal: AbortSignal): Promise<void> {
        const page = new EnginePageMenu(this.session, shell, this.presenter, this.clipboard, menu);
        try {
            const ohm = await this.session.core
                .query(
                    PageContentMenu({
                        windowId: this.session.windowId,
                        pageId: menu.page,
                        linkUrl: menu.params.linkUrl || null,
                        selectionText: menu.params.selectionText || null,
                        isMainFrame: menu.params.isMainFrame,
                        canCheckSpelling: menu.params.canCheckSpelling,
                    }),
                )
                .catch(() => WindowPageMenus.noRows);
            if (!signal.aborted)
                await this.presenter.layer.present(
                    { clientX: menu.params.x, clientY: menu.params.y },
                    page.lines(ohm),
                );
        } finally {
            page.finish();
        }
    }

    // #endregion
}

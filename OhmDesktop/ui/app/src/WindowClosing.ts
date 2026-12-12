import {
    CloseBorrowedWindow,
    ClosePrivateWindowWorkspace,
    CloseWindow,
    RememberWindowsForLaunch,
    WindowCloseQuits,
} from "@ohm/contracts";
import type { OhmKernel, ShellCloseReason, ShellTransport } from "@ohm/core-client";

import type { Session } from "./Session";
import { Quitting } from "./shell/Quitting";
import { WindowPagePlacement } from "./shell/WindowPagePlacement.svelte";

/**
 * However a window is asked to close (its button, Alt+F4, the taskbar), the
 * shell asks the interface first (`onCloseRequested`), and the core hears
 * before the window goes. A window whose interface does not answer closes
 * after a moment anyway. Closing the last window quits Ohm, as it does a
 * Windows app, so when the person closed it the window first asks as
 * quitting does (`Quitting`), and once the core allows it every window
 * closes with the others.
 */
export class WindowClosing {
    // #region Static Variables

    /** Leave time to tell the core before the frame's native close deadline. */
    private static readonly pageCleanupBudget = 1_000;

    // #endregion

    // #region Variables

    private readonly session: Session;
    private readonly shell: ShellTransport;

    // #endregion

    // #region Constructors

    public constructor(session: Session, shell: ShellTransport) {
        this.session = session;
        this.shell = shell;
    }

    // #endregion

    // #region Actions - Browser Windows

    /**
     * A browser window's pages go for good, as a closing Mac window lets its
     * tabs' pages go, so the engine never closes them by itself, which would
     * close their tabs. On quit the browser windows are remembered for the
     * next launch, as quitting the Mac app does.
     */
    public throughCore(): void {
        this.shell.onCloseRequested = (last, stack, pages, reason): void => {
            if (this.session.closing.current) return;
            // A window still showing Setup has opened nothing for the core to close;
            // the unfinished draft starts over at the next launch, as on the Mac.
            if (this.session.setup.current) {
                this.session.closing.current = true;
                void this.shell.close();
                return;
            }
            void this.closeRequested(reason, () =>
                this.releaseWindow(last && !reason.asksPerson, stack, pages).finally(() => this.shell.close()),
            );
        };
    }

    private async releaseWindow(remember: boolean, stack: readonly string[], pages: readonly string[]): Promise<void> {
        const windowIds = stack.map((id) => id.toLowerCase());
        const cleanup = this.releasePages(pages, remember ? [] : windowIds);
        const deadline = AbortSignal.timeout(WindowClosing.pageCleanupBudget);
        const elapsed = new Promise<void>((resolve) =>
            deadline.addEventListener("abort", () => resolve(), { once: true }),
        );
        await Promise.race([cleanup, elapsed]);
        const record = this.session.core.send(
            remember ? RememberWindowsForLaunch({ windowIds }) : CloseWindow({ windowId: this.session.windowId }),
        );
        // An in-flight handoff still has until the native frame's close deadline to finish.
        await Promise.allSettled([cleanup, record]);
    }

    // #endregion

    // #region Actions - Private Browsing

    /**
     * Closing the private window ends private browsing, as the Mac's
     * `privateWindowClosed` does: its pages go, and the core forgets the
     * window and the workspace, whose Quick Windows' pages go with it, so the
     * next private window starts afresh; the engine lets go of the profiles
     * of its Spaces once the window has gone. Nothing of it is remembered for
     * the next launch.
     */
    public endingPrivateBrowsing(): void {
        this.shell.onCloseRequested = (_last, _stack, _pages, reason): void => {
            void this.closeRequested(reason, () =>
                WindowClosing.endPrivateBrowsing(this.shell, this.session.core, this.session.shellWindowId),
            );
        };
    }

    /** Ends the core's private session even during a boot that did not finish. */
    public static async endPrivateBrowsing(
        shell: ShellTransport,
        core: OhmKernel | null,
        windowId: string,
    ): Promise<void> {
        if (core) {
            const close = ClosePrivateWindowWorkspace({ windowId });
            // The core operation is idempotent, including after a lost response.
            await core
                .send(close)
                .catch(() => core.send(close))
                .catch(() => undefined);
        }
        await shell.close().catch(() => undefined);
    }

    // #endregion

    // #region Actions - Blank Windows

    /** Closing a blank window discards its records and leaves its borrowed profile in use. */
    public endingBorrowedWorkspace(): void {
        const { core, workspaceId, closing } = this.session;
        const stop = core.state.subscribe(() => {
            if (closing.current || core.state.workspaces.has(workspaceId)) return;
            stop();
            closing.current = true;
            void this.shell.close();
        });
        this.shell.onCloseRequested = (_last, _stack, _pages, reason): void => {
            void this.closeRequested(reason, () => {
                stop();
                return WindowClosing.endBorrowedBrowsing(this.shell, core, this.session.shellWindowId);
            });
        };
    }

    /** Discards what the native frame owns even when its interface is still starting. */
    public static async endBorrowedBrowsing(
        shell: ShellTransport,
        core: OhmKernel | null,
        windowId: string,
    ): Promise<void> {
        if (core) {
            const close = CloseBorrowedWindow({ windowId });
            await core
                .send(close)
                .catch(() => core.send(close))
                .catch(() => undefined);
        }
        await shell.close().catch(() => undefined);
    }

    // #endregion

    // #region Actions - Quitting

    /**
     * The host's stack contains saved browser windows only. For a person's
     * close, ask the core about every full browsing window before quitting.
     * The closes that follow an allowed quit never ask again.
     */
    private async closeRequested(reason: ShellCloseReason, close: () => Promise<unknown>): Promise<void> {
        const { closing, core, windowId } = this.session;
        if (closing.current) return;
        try {
            if (reason.asksPerson && (await core.query(WindowCloseQuits({ windowId })))) {
                if (!closing.current) await Quitting.of(this.session).closeLastWindow();
                return;
            }
        } catch (error) {
            await this.shell.cancelClose().catch(() => undefined);
            console.error(error);
            return;
        }
        if (closing.current) return;
        closing.current = true;
        await close().catch(() => undefined);
    }

    // #endregion

    // #region Actions - Pages

    private async releasePages(pages: readonly string[], stack: readonly string[]): Promise<void> {
        await Promise.allSettled(
            pages.map((id) => WindowPagePlacement.releaseOnClose(this.session, id.toLowerCase(), stack)),
        );
    }

    // #endregion
}

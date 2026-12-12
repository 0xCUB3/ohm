import { OpenTab, TabPlacement } from "@ohm/contracts";
import type { ShellTransport } from "@ohm/core-client";

import type { Session } from "./Session";

/**
 * The addresses another window hands the private window, as the Mac's
 * `openInPrivateWindow` does for Open Page in Private Window: those it
 * queued until its session starts, then any that arrive while it is open, each
 * in a new tab after the one it shows, in the Space it shows.
 */
export class HandedAddresses {
    // #region Variables

    private readonly session: Session;
    private readonly shell: ShellTransport;
    /** Opens run one after another, in the order they were handed over. */
    private queue: Promise<void>;
    private readonly hears: (urls: readonly string[]) => void;

    // #endregion

    // #region Constructors

    private constructor(session: Session, shell: ShellTransport) {
        this.session = session;
        this.shell = shell;
        this.queue = Promise.resolve();
        this.hears = (urls): void => this.enqueue(urls);
    }

    // #endregion

    // #region Actions - Hearing

    /** Starts `session`'s window opening the addresses handed to it; answers the call that stops it. */
    public static hear(session: Session): () => void {
        const shell = session.shell;
        if (!shell) return (): void => {};
        return new HandedAddresses(session, shell).start();
    }

    private start(): () => void {
        let listening = true;
        void this.shell
            .takeWindowOpens()
            .then((urls) => {
                if (listening) this.enqueue(urls);
            })
            .catch(console.error)
            .finally(() => {
                if (listening) this.shell.onOpenAddresses = this.hears;
            });
        return (): void => {
            listening = false;
            if (this.shell.onOpenAddresses === this.hears) this.shell.onOpenAddresses = undefined;
        };
    }

    private enqueue(urls: readonly string[]): void {
        this.queue = this.queue.then(() => this.open(urls)).catch(() => undefined);
    }

    // #endregion

    // #region Actions - Opening

    /** Opens `urls` as tabs the window shows, one after another, after the tab it shows. */
    private async open(urls: readonly string[]): Promise<void> {
        const { core, workspaceId, windowId } = this.session;
        const window = core.state.windows.get(windowId);
        const spaceId = window?.shownSpaceId;
        if (!spaceId) return;
        let afterTabId = window.shownTabs.find((shown) => shown.spaceId === spaceId)?.tabId ?? null;
        for (const address of urls) {
            const tabId = crypto.randomUUID();
            try {
                await core.send(
                    OpenTab({
                        workspaceId,
                        windowId,
                        spaceId,
                        tabId,
                        content: { address, view: null, title: null },
                        placement: TabPlacement.current,
                        afterTabId,
                        shows: true,
                        placesAsNewTab: false,
                        savesInSavedFolder: false,
                    }),
                );
                afterTabId = tabId;
            } catch {
                // The core refused the address; the rest still open.
            }
        }
    }

    // #endregion
}

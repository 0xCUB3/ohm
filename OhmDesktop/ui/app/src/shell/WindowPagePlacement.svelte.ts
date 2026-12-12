import { untrack } from "svelte";

import { PagePhase, type PageState, ReleasePage } from "@ohm/contracts";

import type { Session } from "../Session";
import { SpaceAccess } from "../spaces/SpaceAccess";
import { SpaceCards } from "./SpaceCards";
import { WindowFrameState } from "./WindowFrameState";
import type { WindowSpaceState } from "./WindowSpaceState.svelte";

/** Gives one window the live page, as BrowserPageRuntimeStore does on the Mac. */
export class WindowPagePlacement {
    // #region Variables

    private readonly projection: WindowSpaceState;

    private readonly selection = $derived.by(() => [this.projection.space?.id, ...this.projection.shownCards].join());
    private readonly active = $derived.by(() => {
        const shell = this.projection.session.shell;
        return !!shell && WindowFrameState.frameOf(shell).active;
    });

    // #endregion

    // #region Constructors

    public constructor(projection: WindowSpaceState) {
        this.projection = projection;
        $effect(() => {
            const { session, shownSpaceLocked } = projection;
            const shell = session.shell;
            if (!shell || !session.role.savesWindow || shownSpaceLocked || session.closing.current) return;
            if (!this.active) return;
            void this.selection;
            untrack(() => {
                for (const tabId of projection.shownCards) {
                    const page = projection.pageFor(tabId);
                    if (page?.phase === PagePhase.live && page.windowId !== session.windowId)
                        this.take(page.id, () => shell.frame.active);
                }
            });
        });
        $effect(() => {
            const { session, shownCards, shownSpaceLocked } = projection;
            if (!session.shell || !session.role.savesWindow || shownSpaceLocked || session.closing.current) return;
            for (const tabId of shownCards) {
                const page = projection.pageFor(tabId);
                if (page?.phase !== PagePhase.live || page.windowId === session.windowId) continue;
                if (!WindowPagePlacement.shows(session, page, page.windowId))
                    untrack(() => this.take(page.id, () => false));
            }
        });
    }

    // #endregion

    // #region Actions - Claiming

    /** Claims a page without reloading it, keeping both windows' tab selections. */
    public claim(pageId: string): void {
        this.take(pageId, () => true);
    }

    private take(pageId: string, canTake: () => boolean): void {
        const { session } = this.projection;
        // A claimant and a closing window share this lock across their shell documents.
        void navigator.locks
            .request(pageId, async () => {
                const page = session.core.state.pages.get(pageId);
                if (!page || page.windowId === session.windowId || session.closing.current) return;
                if (WindowPagePlacement.shows(session, page, page.windowId) && !canTake()) return;
                await WindowPagePlacement.move(session, page, session.windowId);
            })
            .catch(() => undefined);
    }

    /** Hands back a page or releases it under the same ownership lock a competing claimant needs. */
    public static async releaseOnClose(session: Session, pageId: string, stack: readonly string[]): Promise<void> {
        const { core, windowId } = session;
        await navigator.locks.request(pageId, async () => {
            const page = core.state.pages.get(pageId);
            if (page?.windowId !== windowId) return;
            if (page.phase === PagePhase.live && page.tabId && page.workspaceId === session.workspaceId) {
                for (const destination of stack) {
                    if (destination !== windowId && (await WindowPagePlacement.move(session, page, destination)))
                        return;
                }
            }
            if (core.state.pages.get(pageId)?.windowId === windowId)
                await core.send(ReleasePage({ pageId, keepsState: false }));
        });
    }

    private static shows(session: Session, page: PageState, windowId: string | null): boolean {
        return windowId !== null && WindowPagePlacement.destination(session, page, windowId) !== null;
    }

    private static destination(session: Session, page: PageState, windowId: string): string | null {
        const window = session.state.windows.get(windowId);
        if (!window || !page.tabId || window.workspaceId !== page.workspaceId) return null;
        const spaces = session.state.workspaces.get(window.workspaceId)?.spaces;
        const space = spaces?.get(window.shownSpaceId);
        const source = spaces?.get(page.spaceId);
        if (!space || source?.profileId !== space.profileId || SpaceAccess.shared.isLocked(session.core, space))
            return null;
        const shown = window.shownTabs.find((entry) => entry.spaceId === space.id)?.tabId ?? null;
        return SpaceCards.inSpace(window, space.id, shown).tabIds.includes(page.tabId) ? space.id : null;
    }

    private static async move(session: Session, page: PageState, windowId: string): Promise<boolean> {
        const { core, shell } = session;
        if (!shell || !page.windowId || page.phase !== PagePhase.live) return false;
        try {
            await core.handoffPage(shell, page.id, page.windowId, windowId);
            return true;
        } catch {
            return core.state.pages.get(page.id)?.windowId === windowId;
        }
    }

    // #endregion
}

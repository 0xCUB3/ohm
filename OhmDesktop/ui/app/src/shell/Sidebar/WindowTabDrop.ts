import {
    CanTearOff,
    DropTabInWindow,
    MovePageToWindow,
    OpenBorrowedWindow,
    PagePhase,
    SidebarRowKind,
} from "@ohm/contracts";

import type { Session } from "../../Session";
import type { LiftItem } from "./SidebarLift.svelte";

// #region Types

export interface TabDropPoint {
    readonly x: number;
    readonly y: number;
    readonly anchorX: number;
    readonly anchorY: number;
}

// #endregion

/** Drops one lifted tab into a native window, as BrowserMacWindowDropAction does. */
export class WindowTabDrop {
    // #region Variables

    private readonly session: Session;

    // #endregion

    // #region Constructors

    public constructor(session: Session) {
        this.session = session;
    }

    // #endregion

    // #region Actions - Dropping

    public async place(item: LiftItem, spaceId: string, profileId: string, point: TabDropPoint): Promise<void> {
        const { core, shell, workspaceId, windowId } = this.session;
        if (!shell || item.kind !== SidebarRowKind.tab || item.carried?.folderIds.length) return;
        const tabId = item.id;
        let created: string | null = null;
        let accepted = false;
        try {
            const permission = await core.query(
                CanTearOff({ windowId, spaceId, profileId, tabId, draggedTabs: item.carried?.tabIds ?? null }),
            );
            if (!permission.allowed || this.session.closing.current) return;
            const location = await shell.locateTabDrop(point.x, point.y);
            if (!location) return;
            if (!location.window) {
                created = await shell.openTabDropWindow(
                    spaceId,
                    profileId,
                    point.x,
                    point.y,
                    point.anchorX,
                    point.anchorY,
                );
                if (!created) return;
                await core.send(OpenBorrowedWindow({ windowId: created, workspaceId, spaceId, profileId }));
            }
            const destinationWindowId = location.window ?? created;
            if (!destinationWindowId) return;
            const sourcePage = [...core.state.pages.values()].find(
                (page) => page.tabId === tabId && page.workspaceId === workspaceId && page.windowId === windowId,
            );
            const move = async (): Promise<void> => {
                if (this.session.closing.current) return;
                const page = sourcePage && core.state.pages.get(sourcePage.id);
                if (sourcePage && (page?.windowId !== windowId || page.phase !== sourcePage.phase)) return;
                if (
                    page?.phase.holdsEnginePage &&
                    (page.phase !== PagePhase.live ||
                        !(await core.request(MovePageToWindow({ pageId: page.id, windowId: destinationWindowId }))))
                )
                    return;
                try {
                    await core.send(
                        DropTabInWindow({
                            workspaceId,
                            windowId,
                            spaceId,
                            profileId,
                            tabId,
                            destinationWindowId,
                            pageId: page?.id ?? null,
                        }),
                    );
                    accepted = true;
                } finally {
                    if (page?.phase.holdsEnginePage && !accepted) {
                        const home = core.state.pages.get(page.id)?.windowId;
                        if (home) await core.request(MovePageToWindow({ pageId: page.id, windowId: home }));
                    }
                }
            };
            if (sourcePage) await navigator.locks.request(sourcePage.id, move);
            else await move();
            if (accepted) await shell.focusWindow(destinationWindowId);
        } catch {
            // The source, destination or live page may have gone while the drop was in flight.
        } finally {
            if (created && !accepted) await shell.discardTabDropWindow(created).catch(() => undefined);
        }
    }

    // #endregion
}

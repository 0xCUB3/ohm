import { performPlatformAction, type PlatformActionPerformer, type PlatformActionRequested } from "@ohm/contracts";

// #region Types

/** Whether a window has the person's focus now, which a request that names no window asks. */
export interface WindowFocus {
    readonly isFocused: boolean;
}

/** A window this document draws: what performs its platform actions, and its focus. */
interface AttachedWindow {
    readonly performer: PlatformActionPerformer;
    readonly focus: WindowFocus;
}

// #endregion

/**
 * Hands each `PlatformActionRequested` the core publishes to the window that
 * must perform it, as the Mac's `PlatformActionRouter` does: once the batch
 * that carried it has been applied, so the window acts on the state the core
 * left. A document draws its browser window, and may draw another inside it,
 * as Getting Started draws its practice window, so it holds each window it
 * draws by its id. A request for a window it does not draw is that window's
 * document's, and one that names no window is performed only by a focused
 * window, so two windows never both perform it.
 */
export class PlatformActionDelivery {
    // #region Variables

    private readonly requested: PlatformActionRequested[] = [];
    private readonly windows = new Map<string, AttachedWindow>();

    // #endregion

    // #region Actions - Windows

    /** Makes `performer` perform what the core asks of window `windowId`; answers the call that stops it. */
    public attach(windowId: string, performer: PlatformActionPerformer, focus: WindowFocus): () => void {
        const attached: AttachedWindow = { performer, focus };
        this.windows.set(windowId, attached);
        return (): void => {
            if (this.windows.get(windowId) === attached) this.windows.delete(windowId);
        };
    }

    // #endregion

    // #region Actions - Delivery

    /** Keeps `change` until the batch that carried it has been applied. */
    public request(change: PlatformActionRequested): void {
        this.requested.push(change);
    }

    /**
     * Performs every request the batch just applied carried by the window it
     * is for. A performer that fails reports its error without keeping the
     * rest of the batch's requests from their windows.
     */
    public deliver(): void {
        for (const request of this.requested.splice(0)) {
            for (const window of this.windowsFor(request)) {
                try {
                    performPlatformAction(request.action, window.performer);
                } catch (error) {
                    globalThis.reportError(error);
                }
            }
        }
    }

    /** The window `request` names, if this document draws it, or for one that names none, the focused windows. */
    private windowsFor(request: PlatformActionRequested): readonly AttachedWindow[] {
        if (request.windowId !== null) {
            const named = this.windows.get(request.windowId);
            return named ? [named] : [];
        }
        return [...this.windows.values()].filter((window) => window.focus.isFocused);
    }

    // #endregion
}

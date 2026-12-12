import { tick } from "svelte";

import { ShowTab } from "@ohm/contracts";

import type { WindowPalette } from "../palette/WindowPalette.svelte";
import { ShownPage } from "./ShownPage";
import type { WindowSpaceState } from "./WindowSpaceState.svelte";

/** Hands the keyboard between a Space's cards and the window's address palette. */
export class WindowCardFocus {
    // #region Variables

    /** The window's focused Space, tab and split preferences. */
    private readonly projection: WindowSpaceState;

    /** The window's address editing surface. */
    private readonly palette: WindowPalette;

    // #endregion

    // #region Constructors

    /** Shares the window's current card projection and palette. */
    public constructor(projection: WindowSpaceState, palette: WindowPalette) {
        this.projection = projection;
        this.palette = palette;
    }

    // #endregion

    // #region Actions - Focus

    /** Gives the shown card back the keyboard after the Space pager settles. */
    public restore(): void {
        ShownPage.focus();
    }

    /** A press, keyboard focus or the pointer moving onto a card can make it the focused one. */
    public focusCard(tabId: string, byPointer: boolean): Promise<void> | undefined {
        const { session, space, shownTabId, workspace } = this.projection;
        if (tabId === shownTabId || !space) return;
        if (byPointer) {
            const active = document.activeElement;
            const editing =
                (active instanceof HTMLInputElement || active instanceof HTMLTextAreaElement) &&
                !active.closest(".page-column");
            if (!workspace?.appPreferences.splitFocusFollowsMouse || this.palette.isOpen || editing) return;
        }
        return session.core.send(ShowTab({ windowId: session.windowId, spaceId: space.id, tabId })).then(() => {
            if (byPointer) requestAnimationFrame(ShownPage.focus);
        });
    }

    /** Focuses the card before opening the palette at its address. */
    public async editLocation(tabId: string): Promise<void> {
        await this.focusCard(tabId, false);
        await tick();
        if (this.projection.shownTabId === tabId) this.palette.openLocation(null);
    }

    // #endregion
}

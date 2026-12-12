import { tick } from "svelte";

import { ShownPage } from "./ShownPage";
import type { WindowSidebar } from "./Sidebar/WindowSidebar.svelte";

/** The Windows F6 cycle through the sidebar, location control and document. */
export class WindowRegionFocus {
    // #region Static Variables

    private static readonly address = ".address-summary";
    private static readonly visible = "visible";
    private static readonly mainAddress =
        ".sidebar .address-summary, .space-content-page.live .page-column.focused .address-summary";

    // #endregion

    // #region Actions - Navigation

    /** Moves between the window's live regions without activating a tab or opening the palette. */
    public static async move(sidebar: WindowSidebar, backwards: boolean): Promise<void> {
        if (document.querySelector('[aria-modal="true"]:not([inert]), .context-menu')) return;
        const active = document.activeElement;
        const inAddress = active?.matches(WindowRegionFocus.address);
        const inSidebar = sidebar.element?.contains(active);
        if (backwards ? inAddress : !inAddress && !inSidebar) {
            sidebar.revealForFocus();
            await tick();
            WindowRegionFocus.focusSidebar(sidebar.element);
            return;
        }
        if (backwards ? !inSidebar : inSidebar && !inAddress) {
            if (sidebar.element?.closest("[inert]") && sidebar.element.querySelector(WindowRegionFocus.address)) {
                sidebar.revealForFocus();
                await tick();
            }
            const addresses = [...document.querySelectorAll<HTMLElement>(WindowRegionFocus.mainAddress)];
            const address = addresses.find((button) => WindowRegionFocus.canFocus(button));
            if (address) {
                address.focus({ preventScroll: true });
                return;
            }
        }
        ShownPage.focus();
    }

    private static focusSidebar(sidebar: HTMLElement | null): void {
        if (!sidebar || !WindowRegionFocus.canFocus(sidebar)) return;
        const page = sidebar.querySelector(".space-page:not([inert])");
        const priorities = [
            '.utility-search-input, [data-roving-item][aria-current="page"]',
            '[data-roving-item][tabindex="0"]',
            ".new-tab-row",
        ];
        const row = priorities
            .flatMap((selector) => [...(page?.querySelectorAll<HTMLElement>(selector) ?? [])])
            .find((element) => WindowRegionFocus.canFocus(element));
        (row ?? sidebar).focus({ preventScroll: true });
        row?.scrollIntoView({ block: "nearest" });
    }

    private static canFocus(element: HTMLElement): boolean {
        return (
            !element.closest("[inert], [aria-hidden=true]") &&
            !element.matches(":disabled") &&
            element.getClientRects().length > 0 &&
            getComputedStyle(element).visibility === WindowRegionFocus.visible
        );
    }

    // #endregion
}

import { PagePhase } from "@ohm/contracts";

import { PageStills } from "../spaces/PageStills";
import { TabPictures } from "../switcher/TabPictures";
import type { WindowSpaceState } from "./WindowSpaceState.svelte";

/** Maintains the stills used by the recent-tab switcher and Space previews. */
export class WindowPagePictures {
    // #region Variables

    /** Captures for this window's recent tabs and sidebar previews. */
    public readonly pictures = new TabPictures();

    /** Loaded pages whose current address is due a capture. */
    private readonly pictured: readonly { pageId: string; tabId: string; address: string }[];

    /** Notices when a visible page finishes loading or navigates to a different address. */
    private readonly picturedKey: string;

    // #endregion

    // #region Constructors

    /** Follows the window's visible cards until the window closes. */
    public constructor(projection: WindowSpaceState) {
        $effect(() => () => {
            this.pictures.clear();
            PageStills.shared.clear();
        });
        this.pictured = $derived(
            projection.shownCards.flatMap((tabId) => {
                const shownPage = projection.pages.find((candidate) => candidate.tabId === tabId);
                return shownPage?.phase === PagePhase.live && shownPage.live.url && !shownPage.live.isLoading
                    ? [{ pageId: shownPage.id, tabId, address: shownPage.live.url }]
                    : [];
            }),
        );
        this.picturedKey = $derived(this.pictured.map((entry) => `${entry.pageId} ${entry.address}`).join());
        $effect(() => {
            if (!projection.session.shell || !this.picturedKey) return;
            const timer = setTimeout(() => {
                for (const entry of this.pictured) this.pictures.capture(projection.session.core, entry);
            }, 1500);
            return () => clearTimeout(timer);
        });
    }

    // #endregion
}

import {
    type Change,
    ChangeResponder,
    type InspectorPanel,
    RefreshPageIcon,
    ReleasePage,
    type TabPagePutAway,
} from "@ohm/contracts";

import { Browsing } from "../core/Browsing";
import { GettingStartedGuide } from "../guide/GettingStartedGuide.svelte";
import type { Session } from "../Session";
import { SettingsTabMemory } from "../settings/SettingsTabMemory";
import { DeveloperTools } from "./DeveloperTools/DeveloperTools";
import { PageTabSharing } from "./TabStatus/PageTabSharing.svelte";
import type { WindowFindPages } from "./WindowFindPages.svelte";

/**
 * The work a window asks a page's engine for once the core has decided it:
 * reloading, stopping, finding, inspecting, fetching its icon again, opening a
 * web link in a tab, and putting pages away, as the Mac's `BrowserPage` does
 * on its own page.
 */
export class HostPages extends ChangeResponder {
    // #region Variables

    private readonly session: Session;
    private readonly browsing: Browsing;
    private readonly finds: WindowFindPages;

    // #endregion

    // #region Constructors

    public constructor(session: Session, finds: WindowFindPages) {
        super();
        this.session = session;
        this.finds = finds;
        this.browsing = new Browsing(session);
    }

    // #endregion

    // #region Actions - Residency

    /** Follows the core's changes for views the shell hosts itself. */
    public observe(batch: readonly Change[]): void {
        for (const change of batch) this.respond(change);
    }

    public override tabPagePutAway(change: TabPagePutAway): void {
        const { windowId, workspaceId, state } = this.session;
        if (change.windowId !== windowId || change.workspaceId !== workspaceId) return;
        const shownElsewhere = [...state.windows.values()].some(
            (window) =>
                window.id !== windowId &&
                window.workspaceId === workspaceId &&
                window.cards.some(
                    (cards) => cards.spaceId === window.shownSpaceId && cards.tabIds.includes(change.tabId),
                ),
        );
        if (shownElsewhere) return;
        SettingsTabMemory.shared.release(change.tabId);
        GettingStartedGuide.release(change.tabId);
    }

    // #endregion

    // #region Actions - Loading

    /** Loads the page again, from the network as well when `bypassesCache`. */
    public reload(pageId: string, bypassesCache: boolean): void {
        void this.browsing.reload(pageId, bypassesCache);
    }

    public stop(pageId: string): void {
        void this.browsing.stop(pageId);
    }

    /** Asks the page for its icon again. */
    public refreshIcon(pageId: string): void {
        void this.session.core.request(RefreshPageIcon({ pageId })).catch(() => undefined);
    }

    /** Puts away the live pages of `tabIds`, keeping each page's state for when its tab shows again. */
    public unload(tabIds: readonly string[]): void {
        for (const page of this.session.core.state.pages.values()) {
            if (!page.tabId || !tabIds.includes(page.tabId)) continue;
            void this.session.core.send(ReleasePage({ pageId: page.id, keepsState: true })).catch(() => undefined);
        }
    }

    /** Stops the tab sharing the tab's pages take part in. */
    public stopSharing(tabId: string): void {
        PageTabSharing.shared.stopTab(this.session, tabId);
    }

    // #endregion

    // #region Actions - Find

    /** Shows the page's find bar and gives it the keyboard. */
    public presentFind(pageId: string): void {
        this.finds.present(pageId);
    }

    /** Moves to the next or previous match of the query there is to find again on the page. */
    public findAgain(pageId: string, backwards: boolean): void {
        this.finds.findAgain(pageId, backwards);
    }

    // #endregion

    // #region Actions - Developer Tools

    /** Shows the web inspector for the page, on `panel` or on whichever panel was open last. */
    public inspect(pageId: string, panel: InspectorPanel | null): void {
        DeveloperTools.of(this.session).inspect(pageId, panel);
    }

    // #endregion

    // #region Actions - Links

    /** Opens `address` in a new tab in the window's shown Space. */
    public openLink(address: string): void {
        this.browsing.openLink(address);
    }

    // #endregion
}

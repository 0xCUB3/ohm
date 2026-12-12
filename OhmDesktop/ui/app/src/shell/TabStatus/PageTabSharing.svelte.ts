import { SvelteMap } from "svelte/reactivity";

import {
    EnginePresentationResponder,
    type PageViewClosed,
    StopTabSharing,
    type TabSharingChanged,
} from "@ohm/contracts";
import type { OhmKernel } from "@ohm/core-client";

import type { Session } from "../../Session";

/**
 * Which of the window's pages take part in tab sharing, as the Mac's
 * `BrowserPage.isSharedAsTab` and `isSharingTab` follow `TabSharingChanged`:
 * a page another page shares as a tab, and a page that shares another tab.
 */
export class PageTabSharing extends EnginePresentationResponder {
    // #region Static Variables

    /** The tab sharing the window's pages take part in. */
    public static readonly shared = new PageTabSharing();

    // #endregion

    // #region Variables

    private readonly parts = new SvelteMap<string, TabSharingChanged>();

    // #endregion

    // #region Actions - Reading

    /** Whether another page shares the page `pageId` as a tab. */
    public isShared(pageId: string | null): boolean {
        return !!pageId && (this.parts.get(pageId)?.shared ?? false);
    }

    /** Whether the page `pageId` shares another tab. */
    public isSharing(pageId: string | null): boolean {
        return !!pageId && (this.parts.get(pageId)?.sharing ?? false);
    }

    /** Whether the page takes part in tab sharing either way. */
    public takesPart(pageId: string | null): boolean {
        return this.isShared(pageId) || this.isSharing(pageId);
    }

    /** Whether a page of the tab `tabId` takes part in tab sharing, which its menu offers to stop. */
    public tabTakesPart(session: Session, tabId: string): boolean {
        return this.pagesOf(session, tabId).some((pageId) => this.takesPart(pageId));
    }

    private pagesOf(session: Session, tabId: string): readonly string[] {
        return [...session.state.pages.values()]
            .filter((page) => page.tabId === tabId && page.workspaceId === session.workspaceId)
            .map((page) => page.id);
    }

    // #endregion

    // #region Actions - Sharing

    /** Stops every tab sharing the page takes part in, as the shared tab or as the page that shares one. */
    public stop(core: OhmKernel, pageId: string): void {
        void core.request(StopTabSharing({ pageId })).catch(() => false);
    }

    /** Stops the tab sharing the pages of the tab `tabId` take part in, as its menu's Stop Sharing asks. */
    public stopTab(session: Session, tabId: string): void {
        for (const pageId of this.pagesOf(session, tabId)) {
            if (this.takesPart(pageId)) this.stop(session.core, pageId);
        }
    }

    // #endregion

    // #region Actions - Engine reports

    public override tabSharingChanged(report: TabSharingChanged): void {
        if (report.shared || report.sharing) this.parts.set(report.pageId, report);
        else this.parts.delete(report.pageId);
    }

    public override pageViewClosed(report: PageViewClosed): void {
        this.parts.delete(report.pageId);
    }

    // #endregion
}

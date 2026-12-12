import { SvelteMap } from "svelte/reactivity";

import {
    EnginePresentationResponder,
    type PageNavigationCommitted,
    PagePhase,
    type PageViewClosed,
    type PageViewReady,
    type PageViewUnavailable,
    RetryPageCreation,
} from "@ohm/contracts";

import { Browsing } from "../../core/Browsing";
import type { Session } from "../../Session";

/**
 * The window's pages whose engine couldn't create their view, as the Mac's
 * `BrowserPage.webContentFailureMessage` keeps them after
 * `BrowserPageCreationFailed`: a page shows its process failure from then
 * until its view is ready, it commits a navigation, it closes, or the person
 * successfully retries.
 */
export class WindowProcessFailures extends EnginePresentationResponder {
    // #region Variables

    private readonly browsing: Browsing;
    private readonly session: Session;
    private readonly failed = new SvelteMap<string, PageViewUnavailable>();

    // #endregion

    // #region Constructors

    /** Starts with no failed pages, for the window `session` opens. */
    public constructor(session: Session) {
        super();
        this.session = session;
        this.browsing = new Browsing(session);
    }

    // #endregion

    // #region Actions - Reading

    /** Whether the page `pageId` shows its process failure. */
    public has(pageId: string): boolean {
        return this.session.state.pages.get(pageId)?.phase === PagePhase.failed || this.failed.has(pageId);
    }

    // #endregion

    // #region Actions - Retrying

    /** Tries again to show the page, as the Mac's `BrowserPage.retryAfterProcessFailure` does. */
    public async retry(pageId: string): Promise<void> {
        if (this.session.state.pages.get(pageId)?.phase === PagePhase.failed) {
            await this.session.core.sendQuietly(RetryPageCreation({ pageId })).catch(() => undefined);
            return;
        }
        const failure = this.failed.get(pageId);
        if (!failure) return;
        const reloaded = await this.browsing.reload(pageId).catch(() => false);
        if (reloaded && this.failed.get(pageId) === failure) this.failed.delete(pageId);
    }

    // #endregion

    // #region Actions - Engine reports

    public override pageViewUnavailable(report: PageViewUnavailable): void {
        this.failed.set(report.pageId, report);
    }

    public override pageViewReady(report: PageViewReady): void {
        this.failed.delete(report.pageId);
    }

    public override pageViewClosed(report: PageViewClosed): void {
        this.failed.delete(report.pageId);
    }

    public override pageNavigationCommitted(report: PageNavigationCommitted): void {
        this.failed.delete(report.pageId);
    }

    // #endregion
}

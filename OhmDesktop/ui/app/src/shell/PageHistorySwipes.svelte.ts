import { PagePhase } from "@ohm/contracts";
import type { ShellHistorySwipe } from "@ohm/core-client";

import { Browsing } from "../core/Browsing";
import type { Session } from "../Session";
import { NavigationHistoryControl } from "./NavigationHistoryControl";

// #region Types

/** The arrow and travel of a swipe recognized on one embedded page. */
export interface PageHistorySwipeFeedback {
    readonly pageId: string;
    readonly control: NavigationHistoryControl;
    readonly progress: number;
    readonly forward: boolean;
}

// #endregion

/** Shows a page's swipe and completes Back or Forward, as the Mac's `BrowserDesktopWebView` does. */
export class PageHistorySwipes {
    // #region Variables

    private readonly session: Session;
    private readonly browsing: Browsing;
    private feedback = $state.raw<PageHistorySwipeFeedback | null>(null);

    // #endregion

    // #region Constructors

    public constructor(session: Session) {
        this.session = session;
        this.browsing = new Browsing(session);
        if (session.shell) session.shell.onHistorySwipe = (report) => this.receive(report);
    }

    // #endregion

    // #region Actions - Swiping

    /** The feedback for the card drawing `pageId`. */
    public forPage(pageId: string): PageHistorySwipeFeedback | null {
        return this.feedback?.pageId === pageId ? this.feedback : null;
    }

    private receive(report: ShellHistorySwipe): void {
        const { pageId, progress, complete } = report;
        if (this.feedback?.pageId === pageId) this.feedback = null;
        if (!progress || this.session.closing.current) return;

        const page = this.session.state.pages.get(pageId);
        const control = NavigationHistoryControl.forSwipe(progress);
        if (
            !page ||
            page.workspaceId !== this.session.workspaceId ||
            page.phase !== PagePhase.live ||
            page.live.failure ||
            !control.isAvailable(page)
        )
            return;

        if (complete) {
            control.navigate(this.browsing, page);
            return;
        }
        this.feedback = { pageId, control, progress: Math.abs(progress), forward: progress > 0 };
    }

    // #endregion
}

import type { PageFailure } from "@ohm/contracts";

/**
 * What a page card's failure view explains and offers, as the Mac's
 * `BrowserWebPageFailureOverlay` hands `BrowserNavigationFailureView` a
 * failure, whether going back can leave it, and what Try Again and Go Back do.
 */
export abstract class PageFailureSubject {
    // #region Abstract Methods

    /** The failure the view explains. */
    public abstract get failure(): PageFailure;

    /** Whether Go Back can leave the failure for the page before. */
    public abstract get canGoBack(): boolean;

    /** Tries the page again. */
    public abstract retry(): void;

    /** Leaves the failure for the page before. */
    public abstract goBack(): void;

    // #endregion
}

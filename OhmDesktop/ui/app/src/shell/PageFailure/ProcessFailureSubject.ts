import { NavigationError, type PageFailure, type PageState } from "@ohm/contracts";

import { PageFailureSubject } from "./PageFailureSubject";
import type { WindowProcessFailures } from "./WindowProcessFailures.svelte";

/**
 * A page whose engine couldn't create its view, shown as the Mac's
 * `BrowserWebPageFailureOverlay` shows a process failure: the failure that
 * says the page stopped responding, for the address the page shows, with no
 * way back and Try Again reloading it.
 */
export class ProcessFailureSubject extends PageFailureSubject {
    // #region Static Variables

    /** The engine that reports the failure, which its technical details name; it gives no number of its own. */
    private static readonly engineDomain = "Chromium";

    // #endregion

    // #region Variables

    private readonly page: PageState;
    private readonly failures: WindowProcessFailures;

    public get failure(): PageFailure {
        return {
            error: NavigationError.webContentProcessStopped,
            url: this.page.live.url ?? this.page.live.pendingUrl,
            replacedDocument: true,
            domain: ProcessFailureSubject.engineDomain,
            code: 0n,
        };
    }

    public get canGoBack(): boolean {
        return false;
    }

    // #endregion

    // #region Constructors

    /** The process failure of `page`, which the window's `failures` keep. */
    public constructor(page: PageState, failures: WindowProcessFailures) {
        super();
        this.page = page;
        this.failures = failures;
    }

    // #endregion

    // #region Actions - Answering

    public retry(): void {
        this.failures.retry(this.page.id);
    }

    public goBack(): void {}

    // #endregion
}

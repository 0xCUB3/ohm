import { LoadAddress, type PageFailure, type PageState, StepHistory } from "@ohm/contracts";
import type { OhmKernel } from "@ohm/core-client";

import { PageFailureSubject } from "./PageFailureSubject";

/**
 * A page whose navigation failed, as the core recorded it from
 * `NavigationFailed`: Try Again loads the failed address again and Go Back
 * steps back through the page's history, which leaves the failure first, as
 * the Mac's `retryAfterNavigationFailure` and `returnFromNavigationFailure`
 * do.
 */
export class NavigationFailureSubject extends PageFailureSubject {
    // #region Variables

    private readonly core: OhmKernel;
    private readonly page: PageState;
    private readonly shown: PageFailure;

    public get failure(): PageFailure {
        return this.shown;
    }

    public get canGoBack(): boolean {
        return this.page.live.canGoBack;
    }

    // #endregion

    // #region Constructors

    /** The failure `page` shows now, which `core` recorded. */
    public constructor(core: OhmKernel, page: PageState, failure: PageFailure) {
        super();
        this.core = core;
        this.page = page;
        this.shown = failure;
    }

    // #endregion

    // #region Actions - Answering

    public retry(): void {
        const url = this.shown.url ?? this.page.live.url;
        if (!url) return;
        void this.core.sendQuietly(LoadAddress({ pageId: this.page.id, url }));
    }

    public goBack(): void {
        void this.core.sendQuietly(StepHistory({ pageId: this.page.id, offset: -1 }));
    }

    // #endregion
}

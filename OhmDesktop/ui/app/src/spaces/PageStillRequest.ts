import type { PageCaptured } from "@ohm/contracts";

import { PageCapture } from "./PageCapture";
import type { PageStills } from "./PageStills";

/** A still capture at the size of the page's live card. */
export class PageStillRequest extends PageCapture {
    // #region Static Variables

    private static readonly timeout = 3000;

    // #endregion

    // #region Variables

    /** The engine page the window pictured. */
    public readonly pageId: string;

    /** The card width in CSS pixels. */
    public readonly width: number;

    /** The card height in CSS pixels. */
    public readonly height: number;

    /** When the request left, to keep an older picture from displacing a newer one. */
    public readonly at: number;

    // #endregion

    // #region Constructors

    /** Records the surface's layout at the time of the request. */
    public constructor(pageId: string, width: number, height: number, at: number) {
        super();
        this.pageId = pageId;
        this.width = width;
        this.height = height;
        this.at = at;
    }

    // #endregion

    // #region Actions - Capture

    /** The window can ask for the still again after this timeout. */
    public expiredAt(now: number): boolean {
        return now - this.at > PageStillRequest.timeout;
    }

    /** Whether this request already reserves this page's still. */
    public captures(pageId: string): boolean {
        return pageId === this.pageId;
    }

    /** Makes the picture available once the browser can draw it. */
    public receive(stills: PageStills, captured: PageCaptured): void {
        stills.decode(this, captured);
    }

    /** Clearing the owner drops this outstanding request. */
    public cancel(): void {}

    // #endregion
}

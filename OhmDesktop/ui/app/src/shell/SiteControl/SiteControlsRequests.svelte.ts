import type { CopiedLink, SiteControlTarget } from "@ohm/contracts";

import type { Session } from "../../Session";

// #region Types

/** Site Controls asked to open on a page's QR code. */
export interface QrCodeRequest {
    readonly target: SiteControlTarget;
    readonly link: CopiedLink;
}

// #endregion

/**
 * The page of Site Controls a window was asked to open, as the Mac's
 * `BrowserChromeState.requestSiteControls(_:for:)` keeps it: only the Site
 * Controls of the page it names take it, once, whenever they can open.
 */
export class SiteControlsRequests {
    // #region Static Variables

    /** Each window's requests, by the session it is open over. */
    private static readonly windows = new WeakMap<Session, SiteControlsRequests>();

    // #endregion

    // #region Variables

    /** The QR code asked for, until its page's Site Controls take it. */
    public qrCode = $state.raw<QrCodeRequest | null>(null);

    // #endregion

    // #region Actions - Lookup

    /** The requests of the window open over `session`. */
    public static of(session: Session): SiteControlsRequests {
        const known = SiteControlsRequests.windows.get(session);
        if (known) return known;
        const requests = new SiteControlsRequests();
        SiteControlsRequests.windows.set(session, requests);
        return requests;
    }

    // #endregion

    // #region Actions - Requests

    /** Asks Site Controls to show the captured document's link as a QR code. */
    public showQrCode(target: SiteControlTarget, link: CopiedLink): void {
        this.qrCode = { target, link };
    }

    /** The QR code asked for the page `pageId` names, which this takes, or null. */
    public takeQrCode(pageId: string): QrCodeRequest | null {
        const request = this.qrCode;
        if (request?.target.pageId !== pageId) return null;
        this.qrCode = null;
        return request;
    }

    // #endregion
}

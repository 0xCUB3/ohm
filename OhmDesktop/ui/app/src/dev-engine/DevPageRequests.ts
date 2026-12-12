import {
    type CertificateChain,
    type ExtensionActionList,
    type ExtensionIconList,
    type ExtensionIcons,
    type FindInPage,
    type HasSidePanel,
    type MovePageToWindow,
    type ObserveAudioSpectrum,
    type PageCertificates,
    type PageExtensions,
    type PageIcon,
    type PageIconImage,
    PageRequestResponder,
    type PinnedExtensions,
    readPageRequest,
    type RefreshStoreListing,
    type ReloadPage,
    type ResetPageScale,
    type SetSitePermission,
    type ShowBlockedPopups,
    SidePanelScope,
    SitePermission,
    type StopMediaCapture,
    WireReader,
    WireWriter,
    writePageRequestAnswer,
    type ZoomPage,
} from "@ohm/contracts";
import { type CoreReply, CoreStatus } from "@ohm/core-client";

import type { DevEngine } from "./DevEngine";

/**
 * What the interface asks the development engine's pages directly, as
 * `EnginePage` asks a page's engine on the Mac: the icon the site gave, a
 * zoom, a search. A frame is sandboxed without its own origin, so the engine
 * cannot read its document: a search finds nothing it can count, and the
 * engine presents nothing later, since the development bridge carries no
 * presentations. Every answer is one the engine gives at once.
 */
export class DevPageRequests extends PageRequestResponder {
    // #region Static Variables

    /** The status of a request the engine does not answer: neither an answer nor a rejection. */
    private static readonly unanswered = -1;

    // #endregion

    // #region Variables

    private readonly engine: DevEngine;

    // #endregion

    // #region Constructors

    public constructor(engine: DevEngine) {
        super();
        this.engine = engine;
    }

    // #endregion

    // #region Actions - Answering

    /** The answer to the request `bytes` holds, in the contract's wire format, as a host's direct path answers it. */
    public answer(bytes: Uint8Array): CoreReply {
        const request = readPageRequest(new WireReader(bytes));
        const answer = this.respond(request);
        if (answer === undefined) return { status: DevPageRequests.unanswered, bytes: new Uint8Array() };
        const writer = new WireWriter();
        writePageRequestAnswer(request, writer, answer);
        return { status: CoreStatus.ok, bytes: writer.toBytes() };
    }

    // #endregion

    // #region Actions - Pages

    /** Gives the snapshot session its simulated chain for the current document. */
    public override pageCertificates(request: PageCertificates): CertificateChain {
        return this.engine.siteControlsSnapshot?.certificates(request.pageId) ?? { certificates: [] };
    }

    /** Reloads only in the snapshot session that observes native reloads. */
    public override reloadPage(request: ReloadPage): boolean {
        return this.engine.siteControlsSnapshot?.reload(request.pageId) ?? false;
    }

    /** The engine cannot read a sandboxed frame's text, so it cannot search the page. */
    public override findInPage(request: FindInPage): boolean {
        return this.engine.findFixture?.search(request) ?? false;
    }

    /** A frame moves between windows as it is, since every window of the document draws the engine's frames. */
    public override movePageToWindow(request: MovePageToWindow): boolean {
        return this.engine.pages.has(request.pageId);
    }

    /** The PNG of the icon the page's site gave, once the engine has read it. */
    public override pageIcon(request: PageIcon): PageIconImage {
        return { image: this.engine.pages.get(request.pageId)?.icon ?? null };
    }

    /** A frame is never pinched, so it shows at its zoom already. */
    public override resetPageScale(_request: ResetPageScale): boolean {
        return false;
    }

    /** A sandboxed frame may ask for no permission, so the site's setting has nothing to change. */
    public override setSitePermission(request: SetSitePermission): boolean {
        if (request.permission === SitePermission.popups)
            this.engine.siteControlsSnapshot?.wrotePopupPermission(request.pageId);
        return this.engine.pages.has(request.pageId);
    }

    /** The frame's page card draws it at `factor` times its size. */
    public override zoomPage(request: ZoomPage): boolean {
        const page = this.engine.pages.get(request.pageId);
        if (!page) return false;
        this.engine.zoom(page, request.factor);
        return true;
    }

    // #endregion

    // #region Actions - Extensions

    public override extensionIcons(_request: ExtensionIcons): ExtensionIconList {
        return { icons: [] };
    }

    public override hasSidePanel(_request: HasSidePanel): SidePanelScope {
        return SidePanelScope.Unavailable;
    }

    public override pageExtensions(_request: PageExtensions): ExtensionActionList {
        return { actions: [] };
    }

    public override pinnedExtensions(_request: PinnedExtensions): ExtensionActionList {
        return { actions: [] };
    }

    /** No store listing reviews an install, so there is none to restate. */
    public override refreshStoreListing(_request: RefreshStoreListing): boolean {
        return false;
    }

    // #endregion

    // #region Actions - Media

    /** A frame reports no sound, so there is nothing to measure; the page is there to observe. */
    public override observeAudioSpectrum(request: ObserveAudioSpectrum): boolean {
        return this.engine.pages.has(request.pageId);
    }

    /** A sandboxed frame captures no devices. */
    public override stopMediaCapture(_request: StopMediaCapture): boolean {
        return false;
    }

    // #endregion

    // #region Actions - Pop-ups

    /** A sandboxed frame opens no pop-ups, so the engine blocked none. */
    public override showBlockedPopups(request: ShowBlockedPopups): boolean {
        this.engine.siteControlsSnapshot?.triedOpeningPopups(request.pageId);
        return false;
    }

    // #endregion
}

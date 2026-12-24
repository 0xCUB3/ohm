import type {
    OpenInspector,
    PageState,
    ReloadPage,
    SetSitePermission,
    ShowBlockedPopups,
    SiteControlTarget,
    SiteOrigin,
} from "@ohm/contracts";
import type { OhmKernel } from "@ohm/core-client";

import { ExtensionStore } from "../../ExtensionStore";
import type { Session } from "../../Session";

// #region Types

/** Direct page work a Site Controls action may perform after the core accepts it. */
type SitePageRequest = OpenInspector | ReloadPage | SetSitePermission | ShowBlockedPopups;

// #endregion

/** Rechecks Site Controls' captured document against the window's published state at the native call. */
export class AcceptedSiteAction {
    // #region Variables

    private readonly core: OhmKernel;
    private readonly target: SiteControlTarget;

    /** Whether the captured document and origin are both still published for the window. */
    public get isCurrent(): boolean {
        const page = this.core.state.pages.get(this.target.pageId);
        const document = page?.siteControlDocument;
        return (
            !!document &&
            !!page.phase.holdsEnginePage &&
            document.windowId === this.target.windowId &&
            this.core.state.windows.has(document.windowId) &&
            page.spaceId === this.target.spaceId &&
            document.revision === this.target.documents &&
            AcceptedSiteAction.sameOrigin(document.origin, this.target.origin)
        );
    }

    // #endregion

    // #region Constructors

    /** Captures the same target the core accepted. */
    public constructor(core: OhmKernel, target: SiteControlTarget) {
        this.core = core;
        this.target = target;
    }

    // #endregion

    // #region Actions - Page work

    /** Reads the published target for an engine report about a page. */
    public static targetFor(page: PageState): SiteControlTarget | null {
        const document = page.siteControlDocument;
        return document
            ? {
                  windowId: document.windowId,
                  pageId: page.id,
                  spaceId: page.spaceId,
                  documents: document.revision,
                  origin: document.origin,
              }
            : null;
    }

    /** Compares origin values the core already normalized. */
    public static sameOrigin(left: SiteOrigin | null, right: SiteOrigin | null): boolean {
        return (
            left === right ||
            (!!left && !!right && left.scheme === right.scheme && left.host === right.host && left.port === right.port)
        );
    }

    /** Checks the local document and calls the engine in the same task. */
    public request(request: SitePageRequest): Promise<boolean> {
        if (request.pageId !== this.target.pageId || !this.isCurrent) return Promise.resolve(false);
        return this.core.request(request).catch(() => false);
    }

    /** Whether the current address still names the extension this offer named. */
    private namesListing(extensionId: string): boolean {
        return (
            this.isCurrent &&
            this.core.state.pages.get(this.target.pageId)?.siteControlDocument?.listingExtensionId === extensionId
        );
    }

    /** Checks the listing and starts the existing install in the same task. */
    public installListing(session: Session, extensionId: string): void {
        if (!this.namesListing(extensionId)) return;
        void ExtensionStore.shared.install(session, extensionId, this.target.spaceId, [], this.target.pageId);
    }

    // #endregion
}

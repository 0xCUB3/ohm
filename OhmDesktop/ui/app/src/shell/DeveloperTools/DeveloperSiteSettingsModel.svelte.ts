import { SiteControls, type SiteControlsPermissionMenu } from "@ohm/contracts";

import { CoreAnswer } from "../../core/CoreAnswer.svelte";
import { AcceptedSiteAction } from "../SiteControl/AcceptedSiteAction";
import { SiteCertificate } from "../SiteControl/SiteCertificate.svelte";
import type { DeveloperPageModel } from "./DeveloperPageModel.svelte";

/** The connection, engine and Space permissions in BrowserSiteSettingsContent. */
export class DeveloperSiteSettingsModel {
    // #region Variables

    private readonly tools: DeveloperPageModel;
    private readonly answer: CoreAnswer<SiteControls>;
    public readonly certificate: SiteCertificate;
    public readonly content = $derived.by(() => {
        const content = this.answer.refusal ? null : this.answer.current;
        if (!content) return null;
        void this.tools.session.coreVersion;
        return new AcceptedSiteAction(this.tools.session.core, content.target).isCurrent ? content : null;
    });

    public get mode(): string {
        if (this.tools.automatic) return "On automatically for localhost";
        return this.tools.visible ? "On" : "Off";
    }

    // #endregion

    // #region Constructors

    public constructor(tools: DeveloperPageModel) {
        this.tools = tools;
        this.certificate = new SiteCertificate(tools.session, tools);
        this.answer = new CoreAnswer(tools.session, () => this.question());
    }

    // #endregion

    // #region Actions - Site settings

    public openPermissionMenu(anchor: HTMLElement, menu: SiteControlsPermissionMenu): void {
        const scope = new AcceptedSiteAction(this.tools.session.core, menu.target);
        this.tools.menus.openBelow(anchor, menu, 0, scope);
    }

    public dismiss(): void {
        if (!this.tools.menus.showsMenu) this.tools.closeSiteSettings();
    }

    private question(): SiteControls | null {
        const page = this.tools.page;
        if (!page?.windowId || !page.siteControlDocument?.origin) return null;
        return SiteControls({
            windowId: page.windowId,
            pageId: page.id,
            hasCertificate: this.certificate.hasCertificate,
            pageFacts: this.tools.current().pageFacts,
        });
    }

    // #endregion
}

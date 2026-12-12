import { LaunchEnvironmentStatics, LaunchSetup, RouteExternalLink, StandaloneQuickWindowSpace } from "@ohm/contracts";
import type { OhmKernel, ShellTransport } from "@ohm/core-client";

import { ExternalOpening } from "../ExternalOpening";
import { QuickWindowRequest } from "./QuickWindowRequest";

/**
 * Places the opens that reached Ohm with no browser window on screen, as the
 * Mac's Dock menu and BrowserMacExternalOpening do. The host holds its browser
 * frame out of view until an open needs it.
 */
export class StandaloneQuickLaunch {
    // #region Variables

    private readonly shell: ShellTransport;
    private readonly core: OhmKernel;
    private readonly workspaceId: string;

    // #endregion

    // #region Constructors

    public constructor(shell: ShellTransport, core: OhmKernel, workspaceId: string) {
        this.shell = shell;
        this.core = core;
        this.workspaceId = workspaceId;
    }

    // #endregion

    // #region Actions - Opening

    /** Answers whether the launch opened only Quick Windows and has finished routing. */
    public async open(): Promise<boolean> {
        const { core, shell } = this;
        if ((await core.query(LaunchSetup({ environment: LaunchEnvironmentStatics.installed }))).setup) return false;
        const { urls, stack, opensQuickWindow } = await shell.deferredLaunch();
        const windowIds = stack.map((id) => id.toLowerCase());
        const links: QuickWindowRequest[] = [];
        for (const address of urls) {
            const url = URL.parse(address);
            if (!url || !(await ExternalOpening.acceptsLink(core, url))) return false;
            const place = await core.query(RouteExternalLink({ windowIds, url: url.href }));
            if (!place.opensQuickWindow || !place.spaceId) return false;
            links.push(this.request(place.spaceId, url.href, place.windowId));
        }
        const { spaceId } = opensQuickWindow ? await core.query(StandaloneQuickWindowSpace()) : { spaceId: null };
        if (opensQuickWindow && !spaceId) return false;
        for (const link of links) {
            if (!(await link.open(shell, true))) return false;
        }
        if (spaceId && !(await this.request(spaceId, null, null).open(shell))) return false;
        await shell.finishDeferredLaunch();
        return true;
    }

    private request(spaceId: string, input: string | null, windowId: string | null): QuickWindowRequest {
        return new QuickWindowRequest({
            workspaceId: this.workspaceId,
            windowId,
            spaceId,
            isPrivate: false,
            pageId: null,
            input,
        });
    }

    // #endregion
}

import type { LinkRoute, SpaceState } from "@ohm/contracts";

import type { Session } from "../Session";

/**
 * The routes that send links from other apps to a Space, which the core
 * leaves to the platform (`SettingsSurface.linkRoutes`), as the Mac's
 * BrowserLinkRoutingSection lists them: the routes in the order they are
 * tried, the Spaces a route can open in, and the Space a new route opens in,
 * the one the window shows.
 */
export class LinkRoutes {
    // #region Variables

    /** The session whose core the routes' edits go to. */
    public readonly session: Session;

    /** The routes, in the order they are tried. */
    public get current(): readonly LinkRoute[] {
        return this.session.state.links?.routes ?? [];
    }

    /** The Spaces of the window's workspace, in order. */
    public get spaces(): readonly SpaceState[] {
        const workspace = this.session.state.workspaces.get(this.session.workspaceId);
        return (workspace?.order ?? []).flatMap((id) => workspace?.spaces.get(id) ?? []);
    }

    /** The Space a new route opens in: the one the window shows, else the first. */
    public get newRouteSpaceId(): string {
        return this.session.state.windows.get(this.session.windowId)?.shownSpaceId ?? this.spaces[0]?.id ?? "";
    }

    // #endregion

    // #region Constructors

    public constructor(session: Session) {
        this.session = session;
    }

    // #endregion
}

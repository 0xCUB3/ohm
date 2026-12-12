import {
    AddLinkRoute,
    EditLinkRoute,
    type LinkRoute,
    LinkRouteMatch,
    MoveLinkRoute,
    RemoveLinkRoute,
    SetupLabel,
} from "@ohm/contracts";

import { KeyboardKey } from "../core/KeyboardKey";
import type { Choice } from "./controls";
import type { LinkRoutes } from "./LinkRoutes";
import { SettingsIntent } from "./SettingsIntent";

// #region Types

type RouteUpdate = Partial<
    Pick<LinkRoute, "match" | "pattern" | "isEnabled" | "destinationSpaceId" | "includesInternalLinks">
>;
type PatternKey = KeyboardEvent & { currentTarget: HTMLInputElement };

// #endregion

/** BrowserLinkRoutingSection's Settings form, editing the ordered routes in the core. */
export class LinkRoutingModel {
    // #region Static Variables

    /** How a route can match a link, in the core's order. */
    public static readonly matches = LinkRouteMatch.all.map((match) => ({ value: match, label: match.title }));

    // #endregion

    // #region Variables

    private readonly routes: LinkRoutes;
    private readonly intents: SettingsIntent;

    /** The destinations offered for each route. */
    public readonly destinations: readonly Choice<string>[];

    /** The routes in their matching order. */
    public get current(): readonly LinkRoute[] {
        return this.routes.current;
    }

    // #endregion

    // #region Constructors

    /** Shows the window's ordered routes, applying each change through their session. */
    public constructor(routes: LinkRoutes) {
        this.routes = routes;
        this.intents = new SettingsIntent(routes.session);
        this.destinations = $derived(
            routes.spaces.map((space) => ({
                value: space.id,
                label: space.settings.name || SetupLabel.untitledSpace.text,
            })),
        );
    }

    // #endregion

    // #region Actions - Routes

    /** Adds a route for the window's current Space. */
    public add(): void {
        this.intents.send(
            AddLinkRoute({ routeId: crypto.randomUUID(), destinationSpaceId: this.routes.newRouteSpaceId }),
        );
    }

    /** Updates the fields supplied by one row control. */
    public edit(routeId: string, update: RouteUpdate): void {
        this.intents.send(
            EditLinkRoute({
                routeId,
                match: null,
                pattern: null,
                isEnabled: null,
                destinationSpaceId: null,
                includesInternalLinks: null,
                ...update,
            }),
        );
    }

    /** Commits a pattern on Enter by moving focus out of its input. */
    public finishPattern(event: PatternKey): void {
        if (KeyboardKey.enter.matches(event) && !event.isComposing) event.currentTarget.blur();
    }

    /** Whether the route can be moved earlier. */
    public canMoveUp(index: number): boolean {
        return index > 0;
    }

    /** Whether the route can be moved later. */
    public canMoveDown(index: number): boolean {
        return index + 1 < this.current.length;
    }

    /** Moves the named route one place in the given direction. */
    public move(routeId: string, offset: number): void {
        this.intents.send(MoveLinkRoute({ routeId, offset }));
    }

    /** Deletes the named route. */
    public remove(routeId: string): void {
        this.intents.send(RemoveLinkRoute({ routeId }));
    }

    // #endregion
}

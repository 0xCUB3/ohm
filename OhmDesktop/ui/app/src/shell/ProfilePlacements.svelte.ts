import { untrack } from "svelte";

import { CoreStatus } from "@ohm/core-client";

import type { Session } from "../Session";
import type { WindowSpaceState } from "./WindowSpaceState.svelte";

/**
 * Keeps the shell told which of this window's Spaces holds each profile, so a
 * window the engine opens for itself, such as a page's popup, belongs to a
 * Space, as the core's `EngineWindowPlacement` places it on the Mac: the
 * Space the window shows, or else the first that holds the profile and is
 * open to the person. The core then adopts it as a Quick Window's page.
 */
export class ProfilePlacements {
    // #region Static Variables

    private static readonly retryDelay = 1000;

    // #endregion

    // #region Variables

    private readonly session: Session;
    private readonly projection: WindowSpaceState;
    private sent: { readonly text: string } | null = null;

    // #endregion

    // #region Constructors

    /** Starts keeping the shell told; make it while a component initializes. */
    public constructor(session: Session, projection: WindowSpaceState) {
        this.session = session;
        this.projection = projection;
        $effect(() => this.tell());
        $effect(() => () => {
            this.sent = null;
        });
    }

    // #endregion

    // #region Actions - Placing

    private tell(): void {
        const shell = this.session.shell;
        if (!shell) return;
        const spaces = new Map<string, string>();
        for (const space of this.projection.spaces) {
            if (!spaces.has(space.profileId) && !this.projection.isLocked(space)) spaces.set(space.profileId, space.id);
        }
        const shown = this.projection.space;
        if (shown && !this.projection.shownSpaceLocked) spaces.set(shown.profileId, shown.id);
        const text = JSON.stringify([...spaces]);
        untrack(() => {
            if (text === this.sent?.text) return;
            const sending = { text };
            this.sent = sending;
            void this.send(spaces, sending);
        });
    }

    private async send(spaces: ReadonlyMap<string, string>, sending: { readonly text: string }): Promise<void> {
        if (this.sent !== sending) return;
        const reply = await this.session.shell?.placements(spaces).catch(() => null);
        if (reply?.status === CoreStatus.ok || this.sent !== sending) return;
        setTimeout(() => void this.send(spaces, sending), ProfilePlacements.retryDelay);
    }

    // #endregion
}

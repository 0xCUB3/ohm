import { untrack } from "svelte";

import {
    ChangeResponder,
    EnterPictureInPicture,
    FocusPictureInPictureSource,
    PageMediaActivity,
    PictureInPictureOnTabDeparture,
    type WindowBroughtForward,
} from "@ohm/contracts";

import type { WindowSpaceState } from "./WindowSpaceState.svelte";

/** Follows the cards leaving this window, as BrowserPagePool does on the Mac. */
export class WindowPictureInPicture extends ChangeResponder {
    // #region Static Variables

    /** Time for an accepted renderer request to create the native player. */
    private static readonly entryTimeout = 2000;

    // #endregion

    // #region Variables

    private readonly projection: WindowSpaceState;
    private shown: readonly string[] = [];
    private awaitingEntry = $state<string | null>(null);

    // #endregion

    // #region Constructors

    public constructor(projection: WindowSpaceState) {
        super();
        this.projection = projection;
        $effect(() => {
            const { session } = projection;
            if (!session.shell) return;
            return session.core.state.subscribe((changes) => {
                for (const change of changes) this.respond(change);
            });
        });
        $effect(() => {
            const { session, shownTabId, shownCards, shownSpaceLocked, pagesByTab } = projection;
            if (!session.shell || session.closing.current) return;
            const ordered = !shownSpaceLocked
                ? [...new Set([shownTabId, ...shownCards])].flatMap((tabId) => {
                      const pageId = tabId === null ? undefined : pagesByTab.get(tabId);
                      return pageId ? [pageId] : [];
                  })
                : [];
            untrack(() => this.follow(ordered));
        });
        $effect(() => {
            const pending = this.awaitingEntry;
            if (!pending) return;
            const timer = window.setTimeout(() => this.settle(pending), WindowPictureInPicture.entryTimeout);
            return () => window.clearTimeout(timer);
        });
        $effect(() => {
            const pageId = this.awaitingEntry;
            if (!pageId) return;
            const page = projection.session.state.pages.get(pageId);
            if (!page || (page.live.media & PageMediaActivity.PictureInPicture) === 0) return;
            const isShown = !projection.shownSpaceLocked && projection.livePageIds.has(pageId);
            untrack(() => {
                this.settle(pageId);
                if (isShown) void projection.session.core.sendQuietly(FocusPictureInPictureSource({ pageId }));
            });
        });
    }

    // #endregion

    // #region Actions - Presentation

    /** Gives focus to the window the core restored from the player. */
    public override windowBroughtForward(change: WindowBroughtForward): void {
        const { session } = this.projection;
        if (change.windowId === session.windowId) void session.shell?.focusWindow().catch(() => false);
    }

    private follow(shown: readonly string[]): void {
        const departed = this.shown.filter((pageId) => !shown.includes(pageId));
        this.shown = shown;
        if (departed.length) void this.floatDepartures(departed);
    }

    private async floatDepartures(departed: readonly string[]): Promise<void> {
        const { core, windowId, closing } = this.projection.session;
        const answer = await core
            .query(PictureInPictureOnTabDeparture({ windowId, pageIds: departed }))
            .catch(() => null);
        if (!answer || this.awaitingEntry !== null) return;
        for (const pageId of answer.pageIds) {
            if (closing.current || this.projection.livePageIds.has(pageId)) continue;
            this.awaitingEntry = pageId;
            const accepted = await core
                .request(EnterPictureInPicture({ pageId, includesMuted: answer.includesMuted }))
                .catch(() => false);
            if (accepted) return;
            this.settle(pageId);
        }
    }

    private settle(pageId: string): void {
        if (this.awaitingEntry === pageId) this.awaitingEntry = null;
    }

    // #endregion
}

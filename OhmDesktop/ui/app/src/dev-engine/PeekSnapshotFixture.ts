import { LinkNavigationDecision, PeekRequested } from "@ohm/contracts";

import type { Session } from "../Session";
import type { WindowEngineReports } from "../shell/WindowEngineReports.svelte";

// #region Types

/** A mounted window and the boundary that receives its engine presentations. */
interface PeekSnapshotWindow {
    readonly session: Session;
    readonly reports: Pick<WindowEngineReports, "peekRequested">;
}

// #endregion

/** Simulates a link opening a Peek from a sandboxed frame in the snapshot harness. */
export class PeekSnapshotFixture {
    // #region Variables

    /** The mounted window in this snapshot session. */
    private window?: PeekSnapshotWindow;

    // #endregion

    // #region Constructors

    /** Starts without a mounted window. */
    private constructor() {}

    // #endregion

    // #region Actions - Presenting

    /** Publishes the Peek fixture only in the requested snapshot session. */
    public static install(): PeekSnapshotFixture {
        const fixture = new PeekSnapshotFixture();
        Object.assign(globalThis, { ohmPeekSnapshotFixture: fixture });
        return fixture;
    }

    /** Connects the window's presentation boundary for its lifetime. */
    public attach(session: Session, reports: PeekSnapshotWindow["reports"]): () => void {
        const target = { session, reports };
        this.window = target;
        return () => {
            if (this.window === target) this.window = undefined;
        };
    }

    /** Delivers the link presentation for the page of the fixture's source tab. */
    public openLink(tabId: string, url: string): void {
        const target = this.window;
        if (!target) throw new Error("The Peek fixture has no mounted window.");
        const { session, reports } = target;
        const source = [...session.core.state.pages.values()].find(
            (page) => page.workspaceId === session.workspaceId && page.tabId === tabId,
        );
        if (!source) throw new Error("The Peek fixture has no source page.");
        reports.peekRequested(
            PeekRequested({
                pageId: source.id,
                decision: LinkNavigationDecision.peekModifier,
                url,
                stagedLinkId: null,
            }),
        );
    }

    // #endregion
}

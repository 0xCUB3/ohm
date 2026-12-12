import { BrowsingDataRange, ClearHistory, type SpaceState } from "@ohm/contracts";

import type { Session } from "../Session";
import { IntentQuestion } from "./questions/IntentQuestion";

/**
 * Asks before a Space's history is cleared, which can't be undone, told what
 * it reaches: the group's shared history, or the Space's alone, as the Mac's
 * BrowserSidebarClearHistoryDialog asks. The question goes with the Space it
 * was asked about, and once the window shows another.
 */
export class HistoryClearing extends IntentQuestion {
    // #region Variables

    private readonly spaceId: string;

    public override get isMoot(): boolean {
        const state = this.session.state;
        const shown = state.windows.get(this.session.windowId)?.shownSpaceId === this.spaceId;
        return !shown || !state.workspaces.get(this.session.workspaceId)?.spaces.has(this.spaceId);
    }

    // #endregion

    // #region Constructors

    /** Asks about `space`, whose group has `members` Spaces led by `primaryName`. */
    private constructor(session: Session, space: SpaceState, members: number, primaryName: string) {
        super(
            session,
            {
                title: `Clear history for ${space.settings.name}?`,
                message:
                    members > 1
                        ? `This clears the history ${primaryName} and its Sub-Spaces share.`
                        : "History in other Spaces is not affected.",
                confirmTitle: "Clear History",
                isDestructive: true,
            },
            ClearHistory({ workspaceId: session.workspaceId, spaceId: space.id, range: BrowsingDataRange.allTime }),
        );
        this.spaceId = space.id;
    }

    // #endregion

    // #region Actions - Asking

    /** The question about clearing the history of the Space `spaceId`, or null where the workspace no longer has it. */
    public static about(session: Session, spaceId: string): HistoryClearing | null {
        const workspace = session.core.state.workspaces.get(session.workspaceId);
        const space = workspace?.spaces.get(spaceId);
        if (!workspace || !space) return null;
        const primaryId = space.membership?.primaryId ?? space.id;
        const members = [...workspace.spaces.values()].filter(
            (candidate) => candidate.id === primaryId || candidate.membership?.primaryId === primaryId,
        );
        const primary = workspace.spaces.get(primaryId) ?? space;
        return new HistoryClearing(session, space, members.length, primary.settings.name);
    }

    // #endregion
}

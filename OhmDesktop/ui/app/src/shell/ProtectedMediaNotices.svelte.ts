import { type Change, ChangeResponder, type ProtectedMediaUnplayable } from "@ohm/contracts";

import type { Session } from "../Session";
import { WindowNotices } from "../WindowNotices";
import type { WindowPeek } from "./WindowPeek.svelte";
import type { WindowSpaceState } from "./WindowSpaceState.svelte";

/**
 * Says when a page shown in this window, or in its Peek, asks for protected
 * video that no engine on this device can play, which the core publishes as
 * `ProtectedMediaUnplayable` once per document. The Mac never hears it: a page
 * there moves to an engine that plays protected media.
 */
export class ProtectedMediaNotices extends ChangeResponder<void, boolean> {
    // #region Static Variables

    /** What the window says when a page asks for protected video that Windows cannot play yet. */
    private static readonly unplayable = "Ohm for Windows can't play protected video yet";

    // #endregion

    // #region Variables

    private readonly session: Session;
    private readonly projection: WindowSpaceState;
    private readonly peek: WindowPeek;
    private readonly notices: WindowNotices;

    // #endregion

    // #region Constructors

    /** Subscribes to core change batches for the lifetime of the window. */
    public constructor(
        session: Session,
        projection: WindowSpaceState,
        peek: WindowPeek,
        notices: WindowNotices = WindowNotices.shared,
    ) {
        super();
        this.session = session;
        this.projection = projection;
        this.peek = peek;
        this.notices = notices;
        $effect(() => this.session.core.state.subscribe((changes) => this.observe(changes)));
    }

    // #endregion

    // #region Actions - Observing

    private observe(changes: readonly Change[]): void {
        for (const change of changes) {
            if (this.respond(change)) break;
        }
    }

    /** Posts the protected-video notice when `change` names a page shown in this window. */
    public override protectedMediaUnplayable(change: ProtectedMediaUnplayable): boolean {
        if (
            !this.projection.livePageIds.has(change.pageId) &&
            !(this.peek.isShown && this.peek.peek?.pageId === change.pageId)
        ) {
            return false;
        }
        this.notices.postFailure(ProtectedMediaNotices.unplayable);
        return true;
    }

    // #endregion
}

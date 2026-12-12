import { untrack } from "svelte";

import {
    ApplyManualSetup,
    ImportPreview,
    ImportReviewedSpaces,
    type SetupDraft,
    type SpaceState,
} from "@ohm/contracts";

import type { Session } from "../Session";
import type { SetupImportModel } from "./SetupImportModel.svelte";

/**
 * The Spaces Setup will make, as the core would open them once it applies
 * the draft (ImportPreview of ApplyManualSetup), asked again as the draft
 * changes, the first change at once and the newest at most every 66 ms, as
 * the Mac's preview takes them. Make it during a component's initialization.
 */
export class SetupPreviewSpaces {
    // #region Static Variables

    /** BrowserSetupLiveSessionMetrics.changeInterval: the preview takes the newest draft at most this often. */
    private static readonly changeInterval = 66;

    // #endregion

    // #region Variables

    private readonly session: Session;
    private readonly importing: SetupImportModel;
    private readonly draft: SetupDraft | null;
    private last: number;
    private timer: number | null;
    private request = 0;

    /** The Spaces, as the core last answered them. */
    public current: readonly SpaceState[];

    // #endregion

    // #region Constructors

    /** Follows `session`'s Setup draft. */
    public constructor(session: Session, importing: SetupImportModel) {
        this.session = session;
        this.importing = importing;
        this.draft = $derived.by(() => (session.coreVersion, session.core.state.setupDraft));
        this.last = 0;
        this.timer = null;
        this.current = $state.raw<readonly SpaceState[]>([]);
        $effect(() => {
            const review = this.importing.review;
            if (this.draft || review) untrack(() => this.changed());
        });
        $effect(() => () => this.stop());
    }

    // #endregion

    // #region Actions - Asking

    /** The draft changed: asks at once when it has waited long enough since it last asked, or once it has. */
    private changed(): void {
        this.request++;
        if (this.timer !== null) return;
        const wait = Math.max(0, SetupPreviewSpaces.changeInterval - (performance.now() - this.last));
        if (wait === 0) this.ask();
        else this.timer = window.setTimeout(() => this.ask(), wait);
    }

    private ask(): void {
        const { session } = this;
        this.timer = null;
        this.last = performance.now();
        const request = ++this.request;
        const scope = { workspaceId: session.workspaceId, windowId: session.windowId };
        const importing = this.importing.review?.hasIncludedSpaces === true;
        session.core
            .query(ImportPreview({ import: importing ? ImportReviewedSpaces(scope) : ApplyManualSetup(scope) }))
            .then(
                (preview) => {
                    if (request === this.request) this.current = preview.session.spaces;
                },
                () => undefined,
            );
    }

    private stop(): void {
        this.request++;
        if (this.timer !== null) clearTimeout(this.timer);
    }

    // #endregion
}

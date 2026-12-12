import type { PaletteSpaceMove } from "@ohm/contracts";
import { CoreRejection, type OhmKernel } from "@ohm/core-client";

import { PageStills } from "../spaces/PageStills";
import { SpacePager, type SpaceSelection } from "../spaces/SpacePager";

/** Sends the core pick at the existing pager handoff. */
export class PaletteSpaceHandoff implements SpaceSelection {
    // #region Variables

    private readonly core: OhmKernel;
    private readonly move: PaletteSpaceMove;
    private readonly resolve: (accepted: boolean) => void;
    private readonly reject: (error: unknown) => void;
    private sent: boolean;

    /** Whether the core accepted the pick. */
    public readonly accepted: Promise<boolean>;

    // #endregion

    // #region Constructors

    /** Holds the typed pick and its acknowledgement through the slide. */
    public constructor(core: OhmKernel, move: PaletteSpaceMove) {
        this.core = core;
        this.move = move;
        let resolve!: (accepted: boolean) => void;
        let reject!: (error: unknown) => void;
        this.accepted = new Promise((fulfill, refuse) => {
            resolve = fulfill;
            reject = refuse;
        });
        this.resolve = resolve;
        this.reject = reject;
        this.sent = false;
    }

    // #endregion

    // #region Actions - Handoff

    /** Starts the commit at most once, from either pager handoff. */
    public commit(): void {
        if (this.sent) return;
        this.sent = true;
        PageStills.shared.leaving(this.core);
        void this.core.send(this.move.commit).then(
            () => this.resolve(true),
            (error: unknown) => {
                SpacePager.shared.abandon(this.move.spaceId);
                if (error instanceof CoreRejection) this.resolve(false);
                else this.reject(error);
            },
        );
    }

    /** Stops an uncommitted pick when the underlying slide is replaced. */
    public cancel(): void {
        if (this.sent) return;
        this.sent = true;
        this.resolve(false);
    }

    // #endregion
}

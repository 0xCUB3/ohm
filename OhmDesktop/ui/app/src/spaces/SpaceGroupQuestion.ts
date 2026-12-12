import { WindowQuestion } from "../shell/questions/WindowQuestion";
import type { PendingGroupChange, SpaceQuestions } from "./SpaceQuestions.svelte";

/**
 * Asks before a Space joins a group or leaves one, in the core's words, as
 * the Mac's group change confirmation does. Confirming changes the group
 * once the question has closed; the question goes unanswered with its Space.
 */
export class SpaceGroupQuestion extends WindowQuestion {
    // #region Variables

    private readonly spaces: SpaceQuestions;
    private readonly change: PendingGroupChange;

    public override get isMoot(): boolean {
        return !this.spaces.holds(this.change.spaceId);
    }

    // #endregion

    // #region Constructors

    public constructor(spaces: SpaceQuestions, change: PendingGroupChange) {
        super(change.question);
        this.spaces = spaces;
        this.change = change;
    }

    // #endregion

    // #region Actions - Answers

    public confirm(): void {
        this.spaces.changeGroup(this.change);
    }

    // #endregion
}

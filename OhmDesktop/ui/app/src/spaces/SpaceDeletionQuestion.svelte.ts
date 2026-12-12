import type { SpaceDeletionSuccessor } from "@ohm/contracts";

import { QuestionDetail } from "../shell/questions/QuestionDetail";
import { WindowQuestion } from "../shell/questions/WindowQuestion";
import type { PendingDeletion, SpaceQuestions } from "./SpaceQuestions.svelte";
import SpaceSuccessorChoice from "./SpaceSuccessorChoice.svelte";

/**
 * Asks before a Space and its data are deleted, in the core's words, as the
 * Mac's deletion confirmation does; for a primary that goes alone, with the
 * Mac's choice of the Sub-Space that keeps its group under the message.
 * Confirming deletes it once the question has closed. The question goes
 * unanswered with its Space, or once no Sub-Space is left to keep the group.
 */
export class SpaceDeletionQuestion extends WindowQuestion {
    // #region Variables

    private readonly spaces: SpaceQuestions;
    private readonly pending: PendingDeletion;
    private chosen = $state<string | null>(null);

    /** The choice of the Sub-Space that keeps the group, which a primary deleted alone asks for. */
    private readonly successorChoice = QuestionDetail.of(SpaceSuccessorChoice, { question: this });

    /** The Sub-Spaces that could keep the group, as the workspace still holds them. */
    public readonly successors = $derived.by((): readonly SpaceDeletionSuccessor[] =>
        this.pending.successors.filter((candidate) => this.spaces.holds(candidate.spaceId)),
    );

    /** The Sub-Space that keeps the group: the one chosen while the group still has it, else its first. */
    public readonly successor = $derived.by(
        (): SpaceDeletionSuccessor | null =>
            this.successors.find((candidate) => candidate.spaceId === this.chosen) ?? this.successors[0] ?? null,
    );

    public override get detail(): QuestionDetail | null {
        return this.pending.successors.length > 0 ? this.successorChoice : null;
    }

    public override get isMoot(): boolean {
        if (!this.spaces.holds(this.pending.spaceId)) return true;
        return this.pending.successors.length > 0 && this.successors.length === 0;
    }

    // #endregion

    // #region Constructors

    public constructor(spaces: SpaceQuestions, pending: PendingDeletion) {
        super(pending.question);
        this.spaces = spaces;
        this.pending = pending;
    }

    // #endregion

    // #region Actions - Answers

    /** Makes the Sub-Space `spaceId` the one that keeps the group. */
    public choose(spaceId: string): void {
        this.chosen = spaceId;
    }

    public confirm(): void {
        this.spaces.delete(this.pending, this.successor?.intent ?? this.pending.question.intent);
    }

    // #endregion
}

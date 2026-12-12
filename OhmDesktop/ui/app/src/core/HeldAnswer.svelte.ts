import { type AnswerOfQuery, type Change, isQueryRefreshedBy, type Query } from "@ohm/contracts";
import { CoreRejection, type OhmKernel } from "@ohm/core-client";

import type { AnswerRefreshCheck } from "./AnswerRefreshCheck";
import { PreparedAnswer } from "./PreparedAnswer";

/**
 * The core's answer to a question with no inputs of its own, held for the
 * whole session, as the Settings catalog is: asked before the surface that
 * uses it first paints, and asked again
 * whenever the core publishes a change the question declares refreshes it,
 * keeping the answer it has until the new one is in. Every part of the
 * window that needs it reads this one answer rather than asking again.
 */
export class HeldAnswer<Q extends Query> {
    // #region Variables

    private readonly core: OhmKernel;
    private readonly question: Q;
    private readonly check: AnswerRefreshCheck;
    private latest: AnswerOfQuery<Q>;
    private pending = false;
    private generation = 0;

    /** The core's latest answer, which is there from the start. */
    public get current(): AnswerOfQuery<Q> {
        return this.latest;
    }

    // #endregion

    // #region Constructors

    /** Holds `prepared` for as long as the session lasts, which is as long as the window does. */
    private constructor(core: OhmKernel, prepared: PreparedAnswer<Q>, check: AnswerRefreshCheck) {
        this.core = core;
        this.question = prepared.question;
        this.check = check;
        this.latest = $state.raw(prepared.answer);
        core.state.subscribe((changes) => this.onBatch(changes));
        if (prepared.isStale) this.ask();
    }

    // #endregion

    // #region Actions - Asking

    /** Asks `core` `question` and holds its answer once it is in, checked in development by `check`. */
    public static async ask<Q extends Query>(
        core: OhmKernel,
        question: Q,
        check: AnswerRefreshCheck,
    ): Promise<HeldAnswer<Q>> {
        return new HeldAnswer(core, await PreparedAnswer.ask(core, question), check);
    }

    private onBatch(changes: readonly Change[]): void {
        if (changes.some((change) => isQueryRefreshedBy(this.question, change))) {
            this.check.invalidate();
            this.ask();
            return;
        }
        if (!this.pending) this.check.verify(this.question, this.latest, null, changes);
    }

    private ask(): void {
        const requestId = ++this.generation;
        this.pending = true;
        void this.core.query(this.question).then(
            (answer) => this.accept(requestId, answer),
            (error: unknown) => this.reject(requestId, error),
        );
    }

    private accept(requestId: number, answer: AnswerOfQuery<Q>): void {
        if (requestId !== this.generation) return;
        this.latest = answer;
        this.pending = false;
    }

    /** A refusal keeps the answer held, which is still the core's last word. */
    private reject(requestId: number, error: unknown): void {
        if (requestId !== this.generation) return;
        this.pending = false;
        if (!(error instanceof CoreRejection)) throw error;
    }

    // #endregion
}

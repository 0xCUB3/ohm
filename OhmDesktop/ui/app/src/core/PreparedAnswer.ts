import { type AnswerOfQuery, isQueryRefreshedBy, type Query } from "@ohm/contracts";
import type { OhmKernel } from "@ohm/core-client";

/**
 * The core's answer to a question asked before the surface that shows it
 * appears, so the surface is drawn whole from its first frame rather than
 * empty until the answer comes: a Settings page asked before it takes the
 * place of the one shown, or a utility list before it opens. It remembers
 * whether the core published, while the question was out, a change the
 * question declares refreshes it, which makes the answer one to ask again.
 */
export class PreparedAnswer<Q extends Query> {
    // #region Variables

    /** What was asked. */
    public readonly question: Q;

    /** What the core answered. */
    public readonly answer: AnswerOfQuery<Q>;

    /** Whether a change that refreshes the question came while it was out, so the answer may be behind. */
    public readonly isStale: boolean;

    // #endregion

    // #region Constructors

    private constructor(question: Q, answer: AnswerOfQuery<Q>, isStale: boolean) {
        this.question = question;
        this.answer = answer;
        this.isStale = isStale;
    }

    // #endregion

    // #region Actions - Asking

    /**
     * Asks `core` `question` and answers once the core has. The window
     * shows what this holds in the same turn it arrives in, before any
     * other batch can, so only a change during the wait makes it stale.
     */
    public static async ask<Q extends Query>(core: OhmKernel, question: Q): Promise<PreparedAnswer<Q>> {
        let stale = false;
        const stop = core.state.subscribe((changes) => {
            if (changes.some((change) => isQueryRefreshedBy(question, change))) stale = true;
        });
        try {
            const answer = await core.query(question);
            return new PreparedAnswer(question, answer, stale);
        } finally {
            stop();
        }
    }

    // #endregion
}

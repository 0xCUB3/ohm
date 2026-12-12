import type { AnswerOfQuery, Change, Query, Rejection } from "@ohm/contracts";
import { CoreRejection, type OhmKernel } from "@ohm/core-client";

// #region Types

interface RefreshCheckState {
    mismatches: number;
    pending: number;
    enabled: boolean;
}

interface RefreshCheckHost {
    ohmRefreshCheck?: RefreshCheckState;
}

// #endregion

/**
 * Verifies a held query's `[RefreshedBy]` declaration in development builds and
 * snapshot runs over the development bridge: after a batch that should not refresh the held question, asks the
 * core again and reports any difference with `console.error`, counting
 * mismatches on `globalThis.ohmRefreshCheck` for the snapshot harness.
 */
export class AnswerRefreshCheck {
    // #region Static Variables

    private static readonly checksRefreshes =
        import.meta.env.DEV || new URLSearchParams(location.search).has("sessionSnapshotFixture");

    // #endregion

    // #region Variables

    private readonly core: OhmKernel;
    private readonly state: RefreshCheckState | null;
    private generation = 0;

    // #endregion

    // #region Constructors

    /** Checks answers `core` gives, in a development session (`development`), and nowhere else. */
    public constructor(core: OhmKernel, development: boolean) {
        this.core = core;
        if (development && AnswerRefreshCheck.checksRefreshes) {
            const host = globalThis as RefreshCheckHost;
            this.state =
                host.ohmRefreshCheck ?? (host.ohmRefreshCheck = { mismatches: 0, pending: 0, enabled: true });
        } else {
            this.state = null;
        }
    }

    // #endregion

    // #region Actions - Verification

    /** Invalidates any in-flight verification because a real refresh or question change occurred. */
    public invalidate(): void {
        this.generation += 1;
    }

    /**
     * Re-asks `question` after a non-refreshing `batch` and compares the result
     * against the held answer or refusal. Does nothing outside development sessions.
     */
    public verify<Q extends Query>(
        question: Q,
        heldAnswer: AnswerOfQuery<Q> | null,
        heldRefusal: Rejection | null,
        batch: readonly Change[],
    ): void {
        const state = this.state;
        if (state === null || !state.enabled) return;
        const token = this.generation;
        state.pending += 1;
        void this.core
            .query(question)
            .then(
                (freshAnswer) =>
                    this.compareAnswer(token, state, question, heldAnswer, heldRefusal, freshAnswer, batch),
                (error: unknown) => this.compareError(token, state, question, heldRefusal, error, batch),
            )
            .finally(() => {
                state.pending -= 1;
            });
    }

    private compareAnswer<Q extends Query>(
        token: number,
        state: RefreshCheckState,
        question: Q,
        heldAnswer: AnswerOfQuery<Q> | null,
        heldRefusal: Rejection | null,
        freshAnswer: AnswerOfQuery<Q>,
        batch: readonly Change[],
    ): void {
        if (token !== this.generation) return;
        if (heldRefusal === null && this.sameValue(heldAnswer, freshAnswer)) return;
        this.reportMismatch(state, question, batch);
    }

    private compareError<Q extends Query>(
        token: number,
        state: RefreshCheckState,
        question: Q,
        heldRefusal: Rejection | null,
        error: unknown,
        batch: readonly Change[],
    ): void {
        if (token !== this.generation) return;
        if (!(error instanceof CoreRejection)) return;
        if (heldRefusal !== null && this.sameValue(heldRefusal, error.rejection)) return;
        this.reportMismatch(state, question, batch);
    }

    private reportMismatch(state: RefreshCheckState, question: Query, batch: readonly Change[]): void {
        state.mismatches += 1;
        const changeKinds = [...new Set(batch.map((change) => change.$kind))].join(", ");
        console.error(`[RefreshedBy] ${question.$kind} answer changed after non-refreshing batch [${changeKinds}].`);
    }

    private sameValue(left: unknown, right: unknown): boolean {
        if (Object.is(left, right)) return true;
        if (!(left instanceof Object) || !(right instanceof Object)) return false;
        if (left instanceof Date || right instanceof Date) {
            return left instanceof Date && right instanceof Date && Object.is(left.getTime(), right.getTime());
        }
        if (left instanceof Uint8Array || right instanceof Uint8Array) {
            return left instanceof Uint8Array && right instanceof Uint8Array && this.sameBytes(left, right);
        }
        if (Array.isArray(left) || Array.isArray(right)) {
            return (
                Array.isArray(left) &&
                Array.isArray(right) &&
                left.length === right.length &&
                left.every((item, index) => this.sameValue(item, right[index]))
            );
        }
        const leftRecord = left as Readonly<Record<string, unknown>>;
        const rightRecord = right as Readonly<Record<string, unknown>>;
        const leftKeys = Object.keys(leftRecord);
        const rightKeys = Object.keys(rightRecord);
        return (
            leftKeys.length === rightKeys.length &&
            leftKeys.every(
                (key) => Object.hasOwn(rightRecord, key) && this.sameValue(leftRecord[key], rightRecord[key]),
            )
        );
    }

    private sameBytes(left: Uint8Array, right: Uint8Array): boolean {
        if (left.byteLength !== right.byteLength) return false;
        for (let index = 0; index < left.byteLength; index += 1) {
            if (left[index] !== right[index]) return false;
        }
        return true;
    }

    // #endregion
}

import { readRejection } from "@ohm/contracts";

import { CoreFailure } from "./CoreFailure";
import { CoreRejection } from "./CoreRejection";
import { type CoreReply, CoreStatus } from "./CoreTransport";
import { UnreadableReply } from "./UnreadableReply";

/**
 * How the core answered a transport call (`ohm_status_t`): succeeded (`ok`),
 * refused by a domain rule (`rejected`), or failed unexpectedly (`failed`).
 */
export class ReplyStatus {
    // #region Static Variables

    /** The call succeeded and its bytes carry the expected payload. */
    public static readonly ok = new ReplyStatus(CoreStatus.ok, true, false);

    /** The core refused the call with a wire-encoded `Rejection`. */
    public static readonly rejected = new ReplyStatus(CoreStatus.rejected, false, true);

    /** Any status other than OK or a domain rejection: a caller or build bug. */
    public static readonly failed = new ReplyStatus(null, false, false);

    /** Every reply status the core client distinguishes. */
    public static readonly all: readonly ReplyStatus[] = [ReplyStatus.ok, ReplyStatus.rejected, ReplyStatus.failed];

    // #endregion

    // #region Variables

    /** The wire `ohm_status_t` code for a known status, or null for any other failure code. */
    public readonly code: number | null;

    /** Whether this status represents `CoreStatus.ok`. */
    public readonly isOk: boolean;

    /** Whether this status represents `CoreStatus.rejected`. */
    public readonly isRejected: boolean;

    // #endregion

    // #region Constructors

    private constructor(code: number | null, isOk: boolean, isRejected: boolean) {
        this.code = code;
        this.isOk = isOk;
        this.isRejected = isRejected;
    }

    // #endregion

    // #region Actions - Checking

    /** Resolves the status member for a raw `ohm_status_t` code. */
    public static from(status: number): ReplyStatus {
        if (status === CoreStatus.ok) return ReplyStatus.ok;
        if (status === CoreStatus.rejected) return ReplyStatus.rejected;
        return ReplyStatus.failed;
    }

    /** Validates a call that may answer OK or a domain rejection, throwing otherwise. */
    public verify(reply: CoreReply, what: string): void {
        if (this.isOk) return;
        if (this.isRejected) throw new CoreRejection(UnreadableReply.read(what, reply.bytes, readRejection));
        throw new CoreFailure(reply.status, what);
    }

    /** Validates a call where any non-OK status is a `CoreFailure`, throwing otherwise. */
    public verifyOk(reply: CoreReply, what: string): void {
        if (!this.isOk) throw new CoreFailure(reply.status, what);
    }

    // #endregion
}

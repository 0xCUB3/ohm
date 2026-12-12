/** A status that is neither OK nor a rejection: a caller or build bug (`ohm_app.h`). */
export class CoreFailure extends Error {
    // #region Variables

    /** The numeric `ohm_status_t` returned by the core or host. */
    public readonly status: number;

    // #endregion

    // #region Constructors

    /** Creates a failure error for operation `what` with numeric core `status`. */
    public constructor(status: number, what: string) {
        super(`${what} failed with core status ${status}`);
        this.status = status;
    }

    // #endregion
}

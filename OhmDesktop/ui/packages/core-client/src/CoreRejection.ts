import type { Rejection } from "@ohm/contracts";

/** The rule the core refused an intent or a query with. */
export class CoreRejection extends Error {
    // #region Variables

    /** The typed rejection payload returned by the core. */
    public readonly rejection: Rejection;

    // #endregion

    // #region Constructors

    /** Creates a refusal error wrapping the core's `rejection`. */
    public constructor(rejection: Rejection) {
        super(`The core refused it: ${rejection.$kind}`);
        this.rejection = rejection;
    }

    // #endregion
}

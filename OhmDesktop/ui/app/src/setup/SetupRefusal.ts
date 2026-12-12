import { messageOfRejection, SetupLabel } from "@ohm/contracts";
import { CoreRejection } from "@ohm/core-client";

/**
 * A change to Setup the core refused, told in the core's own words where its
 * rule has some, and otherwise in the Mac's for a refusal nothing explains
 * (`Rejection.unexplained`).
 */
export class SetupRefusal {
    // #region Variables

    /** What the person is told. */
    public readonly message: string;

    // #endregion

    // #region Constructors

    private constructor(message: string) {
        this.message = message;
    }

    // #endregion

    // #region Actions - Telling

    /** The refusal `error` stands for, whatever failed. */
    public static of(error: unknown): SetupRefusal {
        const told = error instanceof CoreRejection ? messageOfRejection(error.rejection) : null;
        return new SetupRefusal(told ?? SetupLabel.unexplained.text);
    }

    // #endregion
}

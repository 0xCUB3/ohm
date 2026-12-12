import { RejectionResponder } from "@ohm/contracts";

/** Recognizes the refusal that means an unlock is already awaiting authentication. */
export class SpaceUnlockRejection extends RejectionResponder<void, boolean> {
    // #region Actions - Recognizing

    /** Identifies a `AuthenticationBusy` refusal. */
    public override authenticationBusy(): true {
        return true;
    }

    // #endregion
}

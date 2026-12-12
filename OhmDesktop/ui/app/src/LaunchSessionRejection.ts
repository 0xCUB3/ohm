import { RejectionResponder } from "@ohm/contracts";

/** Recognizes the refusal that allows launch to create its first session. */
export class LaunchSessionRejection extends RejectionResponder<void, boolean> {
    // #region Actions - Recognizing

    /** Identifies a `NoStoredSession` refusal. */
    public override noStoredSession(): true {
        return true;
    }

    // #endregion
}

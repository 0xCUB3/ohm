import { RejectionResponder } from "@ohm/contracts";

/** Recognizes the refusal that means a cleared batch of tabs is no longer available to restore. */
export class ClearedTabsGoneRejection extends RejectionResponder<void, boolean> {
    // #region Actions - Recognizing

    /** Identifies a `ClearedTabsGone` refusal. */
    public override clearedTabsGone(): true {
        return true;
    }

    // #endregion
}

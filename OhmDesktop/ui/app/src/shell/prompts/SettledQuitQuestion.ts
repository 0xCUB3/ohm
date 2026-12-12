import { RejectionResponder } from "@ohm/contracts";

/** Recognizes the core's refusal for a quit question that no longer waits. */
export class SettledQuitQuestion extends RejectionResponder<void, boolean> {
    // #region Actions - Recognizing

    public override unknownPrompt(): true {
        return true;
    }

    // #endregion
}

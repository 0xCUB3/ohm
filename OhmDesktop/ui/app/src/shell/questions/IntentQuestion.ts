import type { Intent } from "@ohm/contracts";

import type { Session } from "../../Session";
import { type QuestionWording, WindowQuestion } from "./WindowQuestion";

/**
 * A question whose confirmation sends the core one intent, as a Settings row
 * that asks first does (`SettingsConfirmedCommit`, whose words and intent
 * are the core's). A refused intent changes nothing, so the row keeps
 * showing what the core holds.
 */
export class IntentQuestion extends WindowQuestion {
    // #region Variables

    /** The window's session, which the intent goes to the core over. */
    protected readonly session: Session;
    private readonly intent: Intent;

    // #endregion

    // #region Constructors

    public constructor(session: Session, wording: QuestionWording, intent: Intent) {
        super(wording);
        this.session = session;
        this.intent = intent;
    }

    // #endregion

    // #region Actions - Answers

    public confirm(): void {
        void this.session.core.sendQuietly(this.intent);
    }

    // #endregion
}

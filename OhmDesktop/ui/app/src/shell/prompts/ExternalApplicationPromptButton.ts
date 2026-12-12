import type { ExternalApplicationButton, ExternalApplicationChoice } from "@ohm/contracts";

import { QuestionButton } from "../questions/QuestionButton";

/** An answer to the core's external-application question. */
export class ExternalApplicationPromptButton extends QuestionButton {
    // #region Variables

    private readonly choice: ExternalApplicationChoice;
    private readonly answer: (choice: ExternalApplicationChoice) => void;

    // #endregion

    // #region Constructors

    public constructor(button: ExternalApplicationButton, answer: (choice: ExternalApplicationChoice) => void) {
        super(button.title, null, button.isDefault, button.answersEscape, false);
        this.choice = button.choice;
        this.answer = answer;
    }

    // #endregion

    // #region Actions - Answering

    public press(): void {
        this.answer(this.choice);
    }

    // #endregion
}

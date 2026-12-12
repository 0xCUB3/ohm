import { QuestionButton } from "../questions/QuestionButton";
import type { QuitQuestion } from "./QuitQuestion";

/** A button of a question quitting asks, which answers whether Ohm quits. */
export class QuitButton extends QuestionButton {
    // #region Variables

    private readonly question: QuitQuestion;
    private readonly quits: boolean;

    // #endregion

    // #region Constructors

    public constructor(question: QuitQuestion, title: string, quits: boolean, isDefault: boolean) {
        super(title, null, isDefault, !quits, false);
        this.question = question;
        this.quits = quits;
    }

    // #endregion

    // #region Actions - Answering

    public press(): void {
        this.question.answer(this.quits);
    }

    // #endregion
}

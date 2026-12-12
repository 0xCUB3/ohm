import { QuestionDetail } from "../questions/QuestionDetail";
import { QuitButton } from "./QuitButton";
import { QuitQuestion } from "./QuitQuestion";
import type { QuitQuestions } from "./QuitQuestions.svelte";
import QuitSuppression from "./QuitSuppression.svelte";

/**
 * "Quit Ohm?", which the window asks before Ohm quits where the person
 * chose to be asked, as the Mac's `BrowserMacQuit.confirmPersonsQuit` asks
 * it: Quit, the default, and Cancel, with Don't Ask Again, which stops it
 * asking once the person quits.
 */
export class QuitConfirmation extends QuitQuestion {
    // #region Variables

    private readonly questions: QuitQuestions;

    public readonly title = "Quit Ohm?";
    public readonly warns = false;
    public readonly elementId = "ohm-quit-confirmation";
    public readonly buttons: readonly QuitButton[];
    public readonly fields: QuestionDetail;

    /** Whether the person chose not to be asked again. */
    public stopsAsking = $state(false);

    // #endregion

    // #region Constructors

    public constructor(questions: QuitQuestions) {
        super();
        this.questions = questions;
        this.buttons = [new QuitButton(this, "Cancel", false, false), new QuitButton(this, "Quit", true, true)];
        this.fields = QuestionDetail.of(QuitSuppression, { confirmation: this });
    }

    // #endregion

    // #region Actions - Answering

    public answer(quits: boolean): void {
        this.questions.confirmed(this, quits, quits && this.stopsAsking);
    }

    // #endregion
}

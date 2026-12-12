import type { QuestionSheetModel } from "./QuestionSheetModel.svelte";
import type { QuestionView } from "./QuestionView";
import type { WindowQuestions } from "./WindowQuestions.svelte";

/**
 * Whatever the window's one question sheet asks, as the Mac's window
 * presents one alert at a time (`BrowserDialogPresenter`): a question the
 * interface asks before it goes on (`WindowQuestion`), or one the core lists
 * for the window, which a page, a server or a download asks (`ChoiceQuestion`).
 * Each says which component draws it on the sheet, where the keyboard starts
 * and what Return and Escape press, so the sheet's model holds the keyboard
 * and answers keys the same way for every kind.
 */
export abstract class SheetQuestion {
    // #region Variables

    /** Whether the question no longer applies, as one about a Space that has gone: the sheet puts it away unanswered. */
    public get isMoot(): boolean {
        return false;
    }

    // #endregion

    // #region Abstract Methods

    /**
     * What tells this question apart while it shows, which stays the same
     * when the core words it again: the sheet keeps showing it, and what the
     * person typed, for as long as the key is the window's question.
     */
    public abstract readonly key: object | string;

    /** What draws the question on the sheet, answered through the window's `questions`. */
    public abstract view(questions: WindowQuestions): QuestionView;

    /** The control in `sheet` the keyboard starts on as the question appears, or null for the sheet itself. */
    public abstract focusTarget(sheet: HTMLElement): HTMLElement | null;

    /** Escape was pressed on `sheet`, which has already kept it from anything behind the sheet. */
    public abstract answerEscape(sheet: QuestionSheetModel): void;

    /** Return was pressed on `sheet`; a question that leaves Return to the focused control does nothing. */
    public abstract answerReturn(sheet: QuestionSheetModel, event: KeyboardEvent): void;

    // #endregion

    // #region Actions - Ownership

    /** Releases anything entered when this question no longer owns the sheet. */
    public putAway(): void {}

    // #endregion
}

import { ChoiceQuestion } from "../questions/ChoiceQuestion";

/**
 * A question quitting asks in the window that quits, as the Mac's
 * `BrowserMacQuit` and `BrowserDialogPresenter` ask theirs: whether to quit,
 * and whether to quit with downloads in progress. Each answers whether
 * Ohm quits.
 */
export abstract class QuitQuestion extends ChoiceQuestion {
    // #region Variables

    public readonly paragraphs: readonly string[] = [];

    /** The question itself, which no other question is. */
    public get key(): object {
        return this;
    }

    // #endregion

    // #region Abstract Methods

    /** The person answered: Ohm quits when `quits`. */
    public abstract answer(quits: boolean): void;

    // #endregion

    // #region Actions - Settling

    /** Whether the core settled this question as it settled the prompt `promptId` names, which puts it away. */
    public isSettledBy(_promptId: string): boolean {
        return false;
    }

    // #endregion
}

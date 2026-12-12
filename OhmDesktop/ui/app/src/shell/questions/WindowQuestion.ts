import type { QuestionDetail } from "./QuestionDetail";
import QuestionSheet from "./QuestionSheet.svelte";
import type { QuestionSheetModel } from "./QuestionSheetModel.svelte";
import { QuestionView } from "./QuestionView";
import { SheetQuestion } from "./SheetQuestion";
import type { WindowQuestions } from "./WindowQuestions.svelte";

// #region Types

/** What a question says: the words of the core's `SettingsConfirmedCommit`, or the interface's own. */
export interface QuestionWording {
    readonly title: string;
    readonly message: string;
    /** The title of the button that goes ahead. */
    readonly confirmTitle: string;
    /** Whether going ahead deletes or clears, which the Mac's alert draws in red and answers Return with Cancel. */
    readonly isDestructive: boolean;
}

// #endregion

/**
 * A yes-or-no question the window asks before it goes on, as the Mac's
 * alerts ask one: its title, message and confirm button, whether going ahead
 * is destructive, and what confirming does, which each kind of question
 * says for itself. The window shows one at a time on its question sheet
 * (`WindowQuestions`). A question that needs more than its words, such as
 * the deletion's choice of the Sub-Space that keeps the group, adds a
 * detail the sheet draws under the message.
 */
export abstract class WindowQuestion extends SheetQuestion {
    // #region Static Variables

    /** The button that puts the question away and does nothing. */
    public static readonly cancelTitle = "Cancel";

    // #endregion

    // #region Variables

    public readonly title: string;
    public readonly message: string;
    public readonly confirmTitle: string;
    public readonly isDestructive: boolean;

    /** What the sheet draws under the message, where the question needs more than its words. */
    public get detail(): QuestionDetail | null {
        return null;
    }

    /** The question itself, which no other question is. */
    public get key(): object {
        return this;
    }

    // #endregion

    // #region Constructors

    protected constructor(wording: QuestionWording) {
        super();
        this.title = wording.title;
        this.message = wording.message;
        this.confirmTitle = wording.confirmTitle;
        this.isDestructive = wording.isDestructive;
    }

    // #endregion

    // #region Abstract Methods

    /** Does what the person confirmed, once the sheet has begun to go. */
    public abstract confirm(): void;

    // #endregion

    // #region Actions - Answers

    /** The person cancelled: most questions then do nothing. */
    public cancel(): void {}

    // #endregion

    // #region Actions - Sheet

    public view(questions: WindowQuestions): QuestionView {
        return QuestionView.of(questions.presentationKey, QuestionSheet, { question: this, questions });
    }

    /** The button Return should press, which is the confirm button, or Cancel where going ahead is destructive, as the Mac's alerts make Cancel the default then. */
    public focusTarget(sheet: HTMLElement): HTMLElement | null {
        return sheet.querySelector<HTMLElement>(this.isDestructive ? "[data-answer=cancel]" : "[data-answer=confirm]");
    }

    /** Escape cancels. */
    public answerEscape(sheet: QuestionSheetModel): void {
        sheet.cancel();
    }

    /** Return presses the focused button, as the keyboard's own Return does. */
    public answerReturn(_sheet: QuestionSheetModel, _event: KeyboardEvent): void {}

    // #endregion
}

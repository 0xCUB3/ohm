import ChoiceSheet from "./ChoiceSheet.svelte";
import type { QuestionButton } from "./QuestionButton";
import type { QuestionDetail } from "./QuestionDetail";
import type { QuestionSheetModel } from "./QuestionSheetModel.svelte";
import { QuestionView } from "./QuestionView";
import { SheetQuestion } from "./SheetQuestion";
import type { WindowQuestions } from "./WindowQuestions.svelte";

/**
 * A question whose words and buttons come as a list, as the Mac's alert is
 * built (`BrowserDialogPresenter`): its title, the paragraphs under it, any
 * fields it takes, and its buttons left to right. The keyboard starts on its
 * first field, or else on its default button; Return presses the default
 * wherever the focus is, once the sheet is armed, and Escape presses the
 * button that answers it; with neither, the key does nothing.
 */
export abstract class ChoiceQuestion extends SheetQuestion {
    // #region Variables

    /** The id of the sheet's title, which names it. */
    public get titleId(): string {
        return `${this.elementId}-title`;
    }

    /** The ids of the sheet's paragraphs, which describe it, or undefined for none. */
    public get describedBy(): string | undefined {
        if (this.paragraphs.length === 0) return undefined;
        return this.paragraphs.map((_, index) => this.paragraphId(index)).join(" ");
    }

    /** The id of the element that names the question's first field: its first paragraph, or else its title. */
    public get fieldLabelId(): string {
        return this.paragraphs.length > 0 ? this.paragraphId(0) : this.titleId;
    }

    /** The button Return presses, or null. */
    public get defaultButton(): QuestionButton | null {
        return this.buttons.find((button) => button.isDefault) ?? null;
    }

    /** The button Escape presses, or null. */
    public get escapeButton(): QuestionButton | null {
        return this.buttons.find((button) => button.answersEscape) ?? null;
    }

    // #endregion

    // #region Abstract Methods

    public abstract readonly title: string;
    public abstract readonly paragraphs: readonly string[];
    /** Whether the whole question is drawn as a warning, as the Mac's warning-style alert. */
    public abstract readonly warns: boolean;
    /** The buttons, left to right. */
    public abstract readonly buttons: readonly QuestionButton[];
    /** The fields the question takes, drawn under its paragraphs, or null for none. */
    public abstract readonly fields: QuestionDetail | null;
    /** What the ids of the sheet's title and paragraphs start with, which no other question's do. */
    public abstract readonly elementId: string;

    // #endregion

    // #region Actions - Sheet

    /** The id of the paragraph at `index`. */
    public paragraphId(index: number): string {
        return `${this.elementId}-paragraph-${index}`;
    }

    public view(questions: WindowQuestions): QuestionView {
        return QuestionView.of(questions.presentationKey, ChoiceSheet, { question: this, questions });
    }

    public focusTarget(sheet: HTMLElement): HTMLElement | null {
        return (
            sheet.querySelector<HTMLElement>("[data-autofocus]") ?? sheet.querySelector<HTMLElement>("[data-default]")
        );
    }

    public answerEscape(sheet: QuestionSheetModel): void {
        const button = this.escapeButton;
        if (button) sheet.answerFromKey(button);
    }

    public answerReturn(sheet: QuestionSheetModel, event: KeyboardEvent): void {
        if (event.isComposing) return;
        event.preventDefault();
        event.stopPropagation();
        const button = this.defaultButton;
        if (button) sheet.answerFromKey(button);
    }

    // #endregion
}

import type { PromptAction, PromptMove } from "@ohm/contracts";

import { QuestionButton } from "../questions/QuestionButton";
import type { PromptForm } from "./PromptForm";
import type { WindowPrompts } from "./WindowPrompts.svelte";

/**
 * One button of a waiting prompt, exactly as the core describes it
 * (`PromptAction`): its words, whether it is the default, answers Escape or
 * is destructive, and the move pressing it makes, which the window's
 * prompts perform with what the prompt's form holds at that moment.
 */
export class PromptButton extends QuestionButton {
    // #region Variables

    private readonly prompts: WindowPrompts;
    private readonly promptId: string;
    private readonly move: PromptMove;
    private readonly form: PromptForm;

    /** Whether the core accents this button independently of its keys. */
    public readonly isProminent: boolean;

    // #endregion

    // #region Constructors

    /** The button the core describes as `action` on the prompt `promptId` names, whose fields `form` holds. */
    public constructor(prompts: WindowPrompts, promptId: string, action: PromptAction, form: PromptForm) {
        super(action.title, action.accessibilityTitle, action.isDefault, action.answersEscape, action.isDestructive);
        this.prompts = prompts;
        this.promptId = promptId;
        this.move = action.move;
        this.isProminent = action.isProminent;
        this.form = form;
    }

    // #endregion

    // #region Actions - Answering

    public press(): void {
        this.prompts.answer(this.promptId, this.move, this.form);
    }

    // #endregion
}

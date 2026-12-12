import type { ExternalApplicationChoice, ExternalApplicationPrompt } from "@ohm/contracts";

import { ChoiceQuestion } from "../questions/ChoiceQuestion";
import { ExternalApplicationPromptButton } from "./ExternalApplicationPromptButton";

/** The core's hand-off question on the same sheet as the window's other questions. */
export class ExternalApplicationQuestion extends ChoiceQuestion {
    // #region Variables

    public readonly key: string;
    public readonly title: string;
    public readonly paragraphs: readonly string[];
    public readonly warns = false;
    public readonly buttons: readonly ExternalApplicationPromptButton[];
    public readonly fields = null;
    public readonly elementId: string;

    // #endregion

    // #region Constructors

    public constructor(
        key: string,
        prompt: ExternalApplicationPrompt,
        answer: (choice: ExternalApplicationChoice) => void,
    ) {
        super();
        this.key = key;
        this.title = prompt.title;
        this.paragraphs = [prompt.detail];
        this.buttons = prompt.buttons.map((button) => new ExternalApplicationPromptButton(button, answer)).reverse();
        this.elementId = `ohm-external-application-${key}`;
    }

    // #endregion
}

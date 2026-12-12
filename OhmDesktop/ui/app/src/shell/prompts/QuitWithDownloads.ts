import type { QuitWithDownloadsAsked } from "@ohm/contracts";

import type { QuestionDetail } from "../questions/QuestionDetail";
import { QuitButton } from "./QuitButton";
import { QuitQuestion } from "./QuitQuestion";
import type { QuitQuestions } from "./QuitQuestions.svelte";

/**
 * Whether to quit and cancel the downloads still in progress, which the core
 * asks once every page agreed to go (`QuitWithDownloadsAsked`), worded and
 * laid out as the Mac's `BrowserDialogPresenter.approveQuitWithDownloads`:
 * a warning whose default, Keep Browsing, also answers Escape.
 */
export class QuitWithDownloads extends QuitQuestion {
    // #region Variables

    private readonly questions: QuitQuestions;

    /** What the core asked. */
    public readonly asked: QuitWithDownloadsAsked;

    public readonly title: string;
    public readonly warns = true;
    public readonly elementId: string;
    public readonly buttons: readonly QuitButton[];

    public get fields(): QuestionDetail | null {
        return null;
    }

    // #endregion

    // #region Constructors

    public constructor(questions: QuitQuestions, asked: QuitWithDownloadsAsked) {
        super();
        this.questions = questions;
        this.asked = asked;
        this.title =
            asked.liveDownloads === 1
                ? "Quit and cancel the download in progress?"
                : `Quit and cancel ${asked.liveDownloads} downloads in progress?`;
        this.elementId = `ohm-quit-downloads-${asked.promptId}`;
        this.buttons = [new QuitButton(this, "Quit", true, false), new QuitButton(this, "Keep Browsing", false, true)];
    }

    // #endregion

    // #region Actions - Answering

    public answer(quits: boolean): void {
        this.questions.answerDownloads(this, quits);
    }

    // #endregion

    // #region Actions - Settling

    public override isSettledBy(promptId: string): boolean {
        return promptId === this.asked.promptId;
    }

    // #endregion
}

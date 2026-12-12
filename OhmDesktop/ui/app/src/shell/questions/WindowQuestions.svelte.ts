import { untrack } from "svelte";

import type { Session } from "../../Session";
import type { QuestionView } from "./QuestionView";
import type { SheetQuestion } from "./SheetQuestion";
import type { WindowQuestion } from "./WindowQuestion";

// #region Types

/** What the core asks in the window's sheet (`WindowPrompts`): the question it shows there now, or null. */
export interface PromptedQuestions {
    readonly prioritySheet: SheetQuestion | null;
    readonly sheet: SheetQuestion | null;
}

// #endregion

/**
 * The window's questions, as the Mac's window presents one alert at a time:
 * whatever asks hands this its question, the window's one question sheet
 * (`QuestionSheets.svelte`) shows it over the window's cards, and the
 * person's answer goes back to the question. A question asked while another
 * shows takes its place. The questions the core lists for the window, which
 * pages, servers and downloads ask, take the sheet whenever no question of
 * the interface's own shows, one at a time in the order they were asked,
 * and wait meanwhile: a question the person just started is kept until it
 * ends. Each window is its own document, so each keeps one, which anything
 * holding the window's session finds.
 */
export class WindowQuestions {
    // #region Static Variables

    /** Each window's questions, by the session it is open over. */
    private static readonly windows = new WeakMap<Session, WindowQuestions>();

    // #endregion

    // #region Variables

    private asked = $state.raw<WindowQuestion | null>(null);
    private prompted = $state.raw<PromptedQuestions | null>(null);
    private readonly shown: QuestionView | null;
    private holder: SheetQuestion | null = null;
    private presentation = $state.raw<object>({});

    /** The current appearance's identity, including when the same prompt returns. */
    public get presentationKey(): object {
        return this.presentation;
    }

    /** The question the sheet shows, or null while none waits or the one asked no longer applies. */
    public get current(): SheetQuestion | null {
        const priority = this.prompted?.prioritySheet;
        if (priority) return priority;
        const asked = this.asked;
        if (asked && !asked.isMoot) return asked;
        return this.prompted?.sheet ?? null;
    }

    /** What draws the question the sheet shows, or null while it shows none. */
    public get view(): QuestionView | null {
        return this.shown;
    }

    // #endregion

    // #region Constructors

    /** The questions of the window open over `session`. */
    public constructor(session: Session) {
        this.shown = $derived(this.current?.view(this) ?? null);
        WindowQuestions.windows.set(session, this);
        $effect.pre(() => {
            const next = this.current;
            untrack(() => this.transfer(next));
        });
    }

    // #endregion

    // #region Actions - Lookup

    /** The questions of the window `session` is open over, once that window is built. */
    public static of(session: Session): WindowQuestions | undefined {
        return WindowQuestions.windows.get(session);
    }

    // #endregion

    // #region Actions - Asking

    /** Shows the questions the core lists for the window, `prompted`, whenever none of the interface's own shows. */
    public present(prompted: PromptedQuestions): void {
        this.prompted = prompted;
    }

    /** Shows `question`, in place of any question showing. */
    public ask(question: WindowQuestion): void {
        if (!question.isMoot && !this.prompted?.prioritySheet) this.transfer(question);
        this.asked = question;
    }

    /** The person confirmed `question`: the sheet goes, and the question does what it asked. */
    public confirm(question: SheetQuestion): void {
        const asked = this.asked;
        if (!asked || asked !== question) return;
        this.asked = null;
        asked.confirm();
    }

    /** The person cancelled `question`: the sheet goes. */
    public cancel(question: SheetQuestion): void {
        const asked = this.asked;
        if (!asked || asked !== question) return;
        this.asked = null;
        asked.cancel();
    }

    // #endregion

    // #region Actions - Ownership

    /** Clears the previous question before the view can start its outro. */
    private transfer(next: SheetQuestion | null): void {
        if (this.holder?.key !== next?.key) {
            this.holder?.putAway();
            this.presentation = {};
        }
        this.holder = next;
    }

    // #endregion
}

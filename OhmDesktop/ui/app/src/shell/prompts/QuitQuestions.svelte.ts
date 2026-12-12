import {
    AnswerQuitWithDownloads,
    AnswerWindowPrompt,
    AppPreferenceOwnerOf,
    AppPreferenceSwitch,
    messageOfRejection,
    type QuitWithDownloadsAsked,
    SetAppPreferenceSwitch,
} from "@ohm/contracts";
import { CoreRejection } from "@ohm/core-client";

import type { Session } from "../../Session";
import { WindowNotices } from "../../WindowNotices";
import { QuitConfirmation } from "./QuitConfirmation.svelte";
import type { QuitQuestion } from "./QuitQuestion";
import { QuitWithDownloads } from "./QuitWithDownloads";
import { SettledQuitQuestion } from "./SettledQuitQuestion";

/**
 * The questions quitting asks in the window that quits, which the window's
 * sheet shows before any other, as the Mac's `BrowserMacQuit` asks "Quit
 * Ohm?" over the window in front and `BrowserQuitPreparation` asks about
 * downloads in progress there: one at a time, each answered once.
 */
export class QuitQuestions {
    // #region Variables

    private readonly session: Session;
    private asked = $state.raw<QuitQuestion | null>(null);
    private answering: QuitWithDownloads | null = null;
    /** Settles the confirmation that shows, with whether Ohm quits. */
    private confirming: ((quits: boolean) => void) | null = null;

    /** The question the window's sheet asks for quitting now, or null. */
    public get sheet(): QuitQuestion | null {
        return this.asked;
    }

    // #endregion

    // #region Constructors

    public constructor(session: Session) {
        this.session = session;
    }

    // #endregion

    // #region Actions - Confirming

    /** Asks "Quit Ohm?", answering whether the person chose to quit. */
    public confirm(): Promise<boolean> {
        this.confirming?.(false);
        return new Promise((resolve) => {
            this.confirming = resolve;
            this.asked = new QuitConfirmation(this);
        });
    }

    /**
     * The person answered `question`: Ohm quits when `quits`, and stops
     * asking from now on when `stopsAsking`, as Don't Ask Again does.
     */
    public async confirmed(question: QuitConfirmation, quits: boolean, stopsAsking: boolean): Promise<void> {
        if (this.asked !== question) return;
        this.asked = null;
        const confirming = this.confirming;
        this.confirming = null;
        if (stopsAsking) await this.stopConfirming().catch((error: unknown) => console.error(error));
        confirming?.(quits);
    }

    private async stopConfirming(): Promise<void> {
        const { core, workspaceId } = this.session;
        const owner = await core.query(AppPreferenceOwnerOf({ workspaceId }));
        await core.sendQuietly(
            SetAppPreferenceSwitch({ workspaceId: owner, choice: AppPreferenceSwitch.confirmsQuit, isOn: false }),
        );
    }

    // #endregion

    // #region Actions - Downloads

    /** Asks the question the core asked about the downloads in progress, `asked`. */
    public askDownloads(asked: QuitWithDownloadsAsked): void {
        this.asked = new QuitWithDownloads(this, asked);
    }

    /** The person answered `question`, which the core hears from this window. */
    public async answerDownloads(question: QuitWithDownloads, quits: boolean): Promise<void> {
        if (this.asked !== question || this.answering === question) return;
        this.answering = question;
        const { core, windowId } = this.session;
        const answer = AnswerQuitWithDownloads({ promptId: question.asked.promptId, quits });
        try {
            await core.send(AnswerWindowPrompt({ windowId, answer }));
            this.settle(answer.promptId);
        } catch (error) {
            if (error instanceof CoreRejection) {
                if (new SettledQuitQuestion().respond(error.rejection)) this.settle(answer.promptId);
                else {
                    const message = messageOfRejection(error.rejection);
                    if (message) WindowNotices.shared.postFailure(message);
                }
            } else console.error(error);
        } finally {
            if (this.answering === question) this.answering = null;
        }
    }

    /** The core settled the prompt `promptId` names, which puts its question away. */
    public settle(promptId: string): void {
        if (this.asked?.isSettledBy(promptId)) this.asked = null;
    }

    // #endregion
}

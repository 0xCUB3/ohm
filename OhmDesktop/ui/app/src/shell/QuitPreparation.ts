import {
    CancelQuitPreparation,
    ChangeResponder,
    type CloseReady,
    messageOfRejection,
    PrepareToQuit,
    type PromptSettled,
    type QuitWithDownloadsAsked,
} from "@ohm/contracts";
import { CoreRejection, type OhmKernel, type ShellTransport } from "@ohm/core-client";

import type { Session } from "../Session";
import { WindowNotices } from "../WindowNotices";
import type { QuitQuestions } from "./prompts/QuitQuestions.svelte";

/**
 * One quit the core prepares, as the Mac's `BrowserQuitPreparation` asks it
 * (`PrepareToQuit`): every page that asks before it leaves asks, in its own
 * window, then the person is asked here about the downloads still in
 * progress, and the core answers whether Ohm may quit (`CloseReady`). A
 * quit the core refuses, as while a Space's data is being erased, says why.
 */
export class QuitPreparation extends ChangeResponder {
    // #region Variables

    private readonly requestId: string;
    private readonly questions: QuitQuestions | null;

    /** Whether the core allows Ohm to quit, once it has answered; null until then. */
    private allowed: boolean | null = null;

    // #endregion

    // #region Constructors

    private constructor(requestId: string, questions: QuitQuestions | null) {
        super();
        this.requestId = requestId;
        this.questions = questions;
    }

    // #endregion

    // #region Actions - Preparing

    /** Asks the core of `session` whether Ohm may quit, asking the person through `questions`. */
    public static async prepare(session: Session, questions: QuitQuestions): Promise<boolean> {
        const { core } = session;
        // Using the window's identity lets a reloaded interface cancel its interrupted quit.
        const preparation = new QuitPreparation(session.windowId, questions);
        // The answer can come with the intent's own changes, or later as pages
        // and the person answer, so the window listens before it asks.
        let stop = (): void => undefined;
        const answer = new Promise<boolean>((resolve) => {
            stop = core.state.subscribe((changes) => {
                for (const change of changes) preparation.respond(change);
                if (preparation.allowed !== null) resolve(preparation.allowed);
            });
        });
        try {
            await core.send(PrepareToQuit({ requestId: preparation.requestId }));
            return await answer;
        } catch (error) {
            if (!(error instanceof CoreRejection)) throw error;
            const reason = messageOfRejection(error.rejection);
            if (reason) WindowNotices.shared.postFailure(reason);
            return false;
        } finally {
            stop();
            if (preparation.allowed === null)
                void core.send(CancelQuitPreparation({ requestId: preparation.requestId })).catch(() => undefined);
        }
    }

    /** A reloaded interface no longer has the decision that held its own native close. */
    public static async cancelInterrupted(core: OhmKernel, shell: ShellTransport, windowId: string): Promise<void> {
        const previous = new QuitPreparation(windowId, null);
        for (const change of await core.send(CancelQuitPreparation({ requestId: windowId }))) previous.respond(change);
        if (previous.allowed === false) await shell.cancelClose();
    }

    // #endregion

    // #region Actions - Answers

    public override quitWithDownloadsAsked(change: QuitWithDownloadsAsked): void {
        if (change.requestId === this.requestId) this.questions?.askDownloads(change);
    }

    public override promptSettled(change: PromptSettled): void {
        this.questions?.settle(change.promptId);
    }

    public override closeReady(change: CloseReady): void {
        if (change.requestId === this.requestId) this.allowed = change.allowed;
    }

    // #endregion
}

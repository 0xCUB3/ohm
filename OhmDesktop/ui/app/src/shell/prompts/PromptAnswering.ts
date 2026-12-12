import {
    AnswerAuthentication,
    AnswerExtensionInstall,
    AnswerPermission,
    AnswerScriptDialog,
    AnswerWindowPrompt,
    type PromptCommitMove,
    type PromptMovePerformer,
    type PromptSubmitConsentMove,
    type PromptSubmitPermissionMove,
    type PromptSubmitSignInMove,
    type PromptSubmitTextMove,
} from "@ohm/contracts";

import type { PromptForm } from "./PromptForm";
import type { WindowPrompts } from "./WindowPrompts.svelte";

/**
 * Makes the move one pressed button of a waiting prompt makes, through the
 * core's `PromptMovePerformer`, so a move the core gains fails to compile
 * until it is made here: an intent sent as it came, the sheet closed with
 * nothing sent, or the answer the move names, built at this moment from
 * what the prompt's form holds and sent inside `AnswerWindowPrompt` for the
 * window the move names, so the core answers only what that window lists.
 */
export class PromptAnswering implements PromptMovePerformer {
    // #region Variables

    private readonly prompts: WindowPrompts;
    private readonly promptId: string;
    private readonly form: PromptForm;

    // #endregion

    // #region Constructors

    /** The answer to the prompt `promptId` names, from what `form` holds. */
    public constructor(prompts: WindowPrompts, promptId: string, form: PromptForm) {
        this.prompts = prompts;
        this.promptId = promptId;
        this.form = form;
    }

    // #endregion

    // #region Actions - Moves

    public promptCommitMove(move: PromptCommitMove): void {
        this.prompts.send(this.promptId, move.intent);
    }

    /** The question closes and nothing is sent: it stays put away until it leaves the window's queue. */
    public promptDismissMove(): void {
        this.form.clear();
    }

    public promptSubmitTextMove(move: PromptSubmitTextMove): void {
        const answer = AnswerScriptDialog({ promptId: move.promptId, accepted: true, text: this.form.takeText() });
        this.prompts.send(this.promptId, AnswerWindowPrompt({ windowId: move.windowId, answer }));
    }

    public promptSubmitSignInMove(move: PromptSubmitSignInMove): void {
        const answer = AnswerAuthentication({ promptId: move.promptId, credential: this.form.takeCredential() });
        this.prompts.send(this.promptId, AnswerWindowPrompt({ windowId: move.windowId, answer }));
    }

    public promptSubmitPermissionMove(move: PromptSubmitPermissionMove): void {
        const answer = AnswerPermission({
            promptId: move.promptId,
            grants: move.grants,
            remembers: this.form.remembers,
        });
        this.prompts.send(this.promptId, AnswerWindowPrompt({ windowId: move.windowId, answer }));
    }

    public promptSubmitConsentMove(move: PromptSubmitConsentMove): void {
        const answer = AnswerExtensionInstall({
            promptId: move.promptId,
            accepted: true,
            withholdsSiteAccess: this.form.withholdsSiteAccess,
            copySpaceIds: this.form.copySpaceIds,
        });
        this.prompts.send(this.promptId, AnswerWindowPrompt({ windowId: move.windowId, answer }));
    }

    // #endregion
}

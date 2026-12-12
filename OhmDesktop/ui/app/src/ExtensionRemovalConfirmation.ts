import {
    performPromptMove,
    type PromptAction,
    type PromptCommitMove,
    type PromptDisplay,
    type PromptMovePerformer,
} from "@ohm/contracts";
import { CoreRejection } from "@ohm/core-client";

import type { ExtensionRemovalRequest } from "./ExtensionRemovalRequest";
import { WindowQuestion } from "./shell/questions/WindowQuestion";

/** Adapts the core's removal question and its moves to the window's question sheet. */
export class ExtensionRemovalConfirmation extends WindowQuestion implements PromptMovePerformer {
    // #region Variables

    private readonly request: ExtensionRemovalRequest;
    private readonly confirmAction: PromptAction;
    private readonly cancelAction: PromptAction;

    /** Whether the extension or its Space disappeared while the question was open. */
    public override get isMoot(): boolean {
        const { session, removal } = this.request;
        const state = session.state;
        const space = state.space(session.workspaceId, removal.spaceId);
        return (
            !space ||
            !state.installedExtensions
                .get(space.profileId)
                ?.some((item) => item.id === removal.extensionId && item.changeable)
        );
    }

    // #endregion

    // #region Constructors

    /** Draws the core's words, keeping the actions the core supplied. */
    public constructor(
        request: ExtensionRemovalRequest,
        display: PromptDisplay,
        confirm: PromptAction,
        cancel: PromptAction,
    ) {
        super({
            title: display.title,
            message: display.paragraphs.join("\n\n"),
            confirmTitle: confirm.title,
            isDestructive: confirm.isDestructive,
        });
        this.request = request;
        this.confirmAction = confirm;
        this.cancelAction = cancel;
    }

    // #endregion

    // #region Actions - Responding

    /** Runs the core's confirm action. */
    public override confirm(): void {
        performPromptMove(this.confirmAction.move, this);
    }

    /** Runs the core's cancel action. */
    public override cancel(): void {
        performPromptMove(this.cancelAction.move, this);
    }

    /** Commits the core's removal intent. */
    public promptCommitMove(move: PromptCommitMove): void {
        void this.request.session.core
            .send(move.intent)
            .catch((error: unknown) => {
                if (!(error instanceof CoreRejection)) throw error;
                this.request.store.reportRefusal(error);
            })
            .finally(() => this.request.restateListing());
    }

    /** Closes the question and refreshes the listing where applicable. */
    public promptDismissMove(): void {
        this.request.restateListing();
    }

    /** The question accepts no consent submission. */
    public promptSubmitConsentMove(): never {
        return this.unexpected();
    }

    /** The question accepts no permission submission. */
    public promptSubmitPermissionMove(): never {
        return this.unexpected();
    }

    /** The question accepts no credentials. */
    public promptSubmitSignInMove(): never {
        return this.unexpected();
    }

    /** The question accepts no text. */
    public promptSubmitTextMove(): never {
        return this.unexpected();
    }

    private unexpected(): never {
        throw new Error("Expected the core's extension removal button move");
    }

    // #endregion
}

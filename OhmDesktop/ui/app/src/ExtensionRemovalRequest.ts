import {
    type ButtonPrompt,
    EngineKind,
    ExtensionRemovalQuestion,
    performPromptSurface,
    type PromptSurfacePerformer,
    RefreshStoreListing,
} from "@ohm/contracts";
import { CoreRejection } from "@ohm/core-client";

import { ExtensionRemovalConfirmation } from "./ExtensionRemovalConfirmation";
import type { ExtensionRemoval, ExtensionStore } from "./ExtensionStore";
import type { Session } from "./Session";
import { ExtensionRegistry } from "./settings/ExtensionRegistry";
import { WindowQuestions } from "./shell/questions/WindowQuestions.svelte";

/** Asks the core how to remove one extension and presents its question in the window. */
export class ExtensionRemovalRequest implements PromptSurfacePerformer {
    // #region Variables

    /** The window the question belongs to. */
    public readonly session: Session;

    /** The profile's Space, extension and optional listing that requested the removal. */
    public readonly removal: ExtensionRemoval;

    /** The extension store that reports refusals. */
    public readonly store: ExtensionStore;

    // #endregion

    // #region Constructors

    /** The new request, before the core answers it. */
    public constructor(session: Session, removal: ExtensionRemoval, store: ExtensionStore) {
        this.session = session;
        this.removal = removal;
        this.store = store;
    }

    // #endregion

    // #region Actions - Asking

    /** Loads an as-yet unlisted profile and asks its removal question. */
    public async ask(): Promise<void> {
        const { core, workspaceId } = this.session;
        const { spaceId, extensionId } = this.removal;
        const space = core.state.space(workspaceId, spaceId);
        try {
            if (space && !core.state.installedExtensions.has(space.profileId)) {
                await ExtensionRegistry.of(this.session).list(space);
            }
            const surface = await core.query(
                ExtensionRemovalQuestion({ spaceId, engine: EngineKind.chromium, extensionId }),
            );
            performPromptSurface(surface, this);
        } catch (error: unknown) {
            if (!(error instanceof CoreRejection)) throw error;
            this.store.reportRefusal(error);
            this.restateListing();
        }
    }

    /** Passes the core's button question to the window's single question sheet. */
    public buttonPrompt(prompt: ButtonPrompt): void {
        const { display } = prompt;
        const confirm = display.actions.find((action) => action.isDestructive);
        const cancel = display.actions.find((action) => action.answersEscape);
        if (!confirm || !cancel) this.unexpected();
        WindowQuestions.of(this.session)?.ask(new ExtensionRemovalConfirmation(this, display, confirm, cancel));
    }

    /** Removal does not ask for an anchored permission. */
    public anchoredPermissionPrompt(): never {
        return this.unexpected();
    }

    /** Removal does not ask for install consent. */
    public extensionConsentPrompt(): never {
        return this.unexpected();
    }

    /** Removal does not ask for a file destination. */
    public fileDestinationPrompt(): never {
        return this.unexpected();
    }

    /** Removal does not ask for text. */
    public scriptTextPrompt(): never {
        return this.unexpected();
    }

    /** Removal does not ask for sign-in. */
    public signInPrompt(): never {
        return this.unexpected();
    }

    private unexpected(): never {
        throw new Error("Expected the core's extension removal button question");
    }

    /** Restates the requesting listing's button after the question settles. */
    public restateListing(): void {
        const { pageId } = this.removal;
        if (pageId) void this.session.core.request(RefreshStoreListing({ pageId }));
    }

    // #endregion
}

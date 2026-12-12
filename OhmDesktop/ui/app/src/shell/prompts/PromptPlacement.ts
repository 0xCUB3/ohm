import {
    type AnchoredPermissionPrompt,
    type ButtonPrompt,
    type ExtensionConsentPrompt,
    type FileDestinationPrompt,
    performPromptSurface,
    type PromptSurface,
    type PromptSurfacePerformer,
    type ScriptTextPrompt,
    type SignInPrompt,
} from "@ohm/contracts";

import { ButtonPromptQuestion } from "./ButtonPromptQuestion";
import type { ConsentQuestion, DestinationQuestion } from "./PromptPlaces";
import type { PromptQuestion } from "./PromptQuestion";
import { ScriptTextQuestion } from "./ScriptTextQuestion";
import { SignInQuestion } from "./SignInQuestion";
import { WaitingPermission } from "./WaitingPermission";
import type { WindowPrompts } from "./WindowPrompts.svelte";

// #region Types

/** The places one answer's prompts go to, which each placement adds to. */
export interface PromptPlaceLists {
    readonly sheets: PromptQuestion[];
    readonly permissions: Map<string, WaitingPermission>;
    readonly destinations: DestinationQuestion[];
    readonly consents: Map<string, ConsentQuestion>;
}

// #endregion

/**
 * Puts one waiting prompt where its surface says it shows, through the
 * core's `PromptSurfacePerformer`: the one place each kind of surface meets
 * what draws it, so a kind the core gains fails to compile until it is
 * shown. A question with buttons, a script's text field and a sign-in go to
 * the window's question sheet; a permission request to its page's Site
 * Controls; a file's destination to the shell's chooser; an extension's
 * consent to its install review.
 */
export class PromptPlacement implements PromptSurfacePerformer {
    // #region Variables

    private readonly prompts: WindowPrompts;
    private readonly promptId: string;
    private readonly places: PromptPlaceLists;

    // #endregion

    // #region Constructors

    /** Places the prompt `promptId` names, shown as `surface`, for the window's `prompts`, in `places`. */
    public constructor(prompts: WindowPrompts, promptId: string, surface: PromptSurface, places: PromptPlaceLists) {
        this.prompts = prompts;
        this.promptId = promptId;
        this.places = places;
        performPromptSurface(surface, this);
    }

    // #endregion

    // #region Actions - Surfaces

    public buttonPrompt(surface: ButtonPrompt): void {
        this.places.sheets.push(
            new ButtonPromptQuestion(this.prompts, this.promptId, surface, this.prompts.fieldsOf(this.promptId)),
        );
    }

    public scriptTextPrompt(surface: ScriptTextPrompt): void {
        this.places.sheets.push(
            new ScriptTextQuestion(this.prompts, this.promptId, surface, this.prompts.fieldsOf(this.promptId)),
        );
    }

    public signInPrompt(surface: SignInPrompt): void {
        this.places.sheets.push(
            new SignInQuestion(this.prompts, this.promptId, surface, this.prompts.fieldsOf(this.promptId)),
        );
    }

    /** A page's first request waits in its Site Controls; one asked after it waits its turn, as the Mac's queue does. */
    public anchoredPermissionPrompt(surface: AnchoredPermissionPrompt): void {
        if (this.places.permissions.has(surface.pageId)) return;
        const choice = this.prompts.choiceOf(this.promptId, surface.remembers);
        this.places.permissions.set(
            surface.pageId,
            new WaitingPermission(this.prompts, this.promptId, surface, choice),
        );
    }

    public fileDestinationPrompt(surface: FileDestinationPrompt): void {
        this.places.destinations.push({ promptId: this.promptId, surface });
    }

    public extensionConsentPrompt(surface: ExtensionConsentPrompt): void {
        this.places.consents.set(surface.installId, { promptId: this.promptId, surface });
    }

    // #endregion
}

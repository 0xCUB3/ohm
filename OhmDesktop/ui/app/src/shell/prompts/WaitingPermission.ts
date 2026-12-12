import type { AnchoredPermissionPrompt, PromptMove } from "@ohm/contracts";

import type { PermissionChoice } from "./PermissionChoice.svelte";
import { PromptButton } from "./PromptButton";
import type { WindowPrompts } from "./WindowPrompts.svelte";

/**
 * A site's permission request waiting in its page's Site Controls, as the
 * Mac's `SiteControlsWaitingItem` shows it (lines 45-67, 105-142): what the
 * site asks, with the core's symbol, the site and the site it asks from
 * inside, Deny and Allow in the core's order with their full names for
 * assistive technologies, and the switch that remembers the answer in the
 * Space. Neither button is the default and neither answers Escape, as the
 * core describes them, so no key pressed in the page grants it.
 */
export class WaitingPermission {
    // #region Variables

    private readonly prompts: WindowPrompts;
    private readonly dismissal: PromptMove | null;

    /** The request, which the panel opens for once as it arrives. */
    public readonly promptId: string;
    public readonly title: string;
    /** The site, and the site it asks from inside where that is another, in reading order. */
    public readonly details: readonly string[];
    public readonly symbol: string;
    public readonly rememberLabel: string;
    public readonly buttons: readonly PromptButton[];
    /** Whether the answer is remembered in the Space, which the person may change before answering. */
    public readonly choice: PermissionChoice;

    // #endregion

    // #region Constructors

    /** The request `promptId` names, described as `surface`, remembered as `choice` says. */
    public constructor(
        prompts: WindowPrompts,
        promptId: string,
        surface: AnchoredPermissionPrompt,
        choice: PermissionChoice,
    ) {
        this.prompts = prompts;
        this.dismissal = surface.dismissal;
        this.promptId = promptId;
        this.title = surface.display.title;
        this.details = surface.display.paragraphs;
        this.symbol = surface.symbol;
        this.rememberLabel = surface.rememberLabel;
        this.choice = choice;
        this.buttons = surface.display.actions.map((action) => new PromptButton(prompts, promptId, action, choice));
    }

    // #endregion

    // #region Actions - Pressing

    /** Starts a pointer gesture on this request's button. */
    public beginPress(event: PointerEvent): void {
        this.choice.gesture.begin(event);
    }

    /** Answers only after the pointer releases over the same button for this request. */
    public finishPress(event: PointerEvent, button: PromptButton): void {
        if (this.choice.gesture.end(event)) button.press();
    }

    /** Answers a focused button after native keyboard or assistive activation. */
    public activate(event: MouseEvent, button: PromptButton): void {
        if (event.detail === 0) button.press();
    }

    /** Drops a canceled pointer gesture. */
    public cancelPress(): void {
        this.choice.gesture.cancel();
    }

    // #endregion

    // #region Actions - Dismissing

    /** Makes the core's dismissal move without reading the remember switch. */
    public dismiss(): void {
        if (this.dismissal) this.prompts.answer(this.promptId, this.dismissal, this.choice);
    }

    // #endregion
}

import type { ExtensionConsentDestination, RoutedExtensionReview } from "@ohm/contracts";

import type { ConsentChoice } from "./ConsentChoice.svelte";
import { PromptButton } from "./PromptButton";
import type { ConsentQuestion } from "./PromptPlaces";
import type { WindowPrompts } from "./WindowPrompts.svelte";

/**
 * One extension install the window reviews, as the core describes it in its
 * stage (`RoutedExtensionReview`) and, while it asks, as its consent
 * describes the package (`ExtensionConsentPrompt`), as the Mac's
 * `BrowserChromeWebStoreInstallView` shows it: its heading and paragraphs,
 * the Space it installs in, the caution, the access it asks for, the choice
 * to hold its site access back and the Spaces a copy may go to, and its
 * buttons in the core's order. Every word is the core's.
 */
export class ExtensionInstallReview {
    // #region Variables

    /** The install. */
    public readonly key: string;
    /** The stage and question these controls belong to. */
    public readonly stageKey: string;
    /** Whether the core is still preparing the package. */
    public readonly isPreparing: boolean;
    public readonly title: string;
    public readonly paragraphs: readonly string[];
    public readonly buttons: readonly PromptButton[];
    /** The consent while the review asks for it, or null while the package is on its way or going in. */
    public readonly consent: ConsentQuestion | null;
    /** What the person chose, which the consent's Add Extension sends. */
    public readonly choice: ConsentChoice;

    /** The identity of the question these buttons answer in this stage. */
    public get actionId(): string {
        return this.consent?.promptId ?? this.key;
    }

    /** The copy destinations the core says are still offered, with their display names. */
    public get destinations(): readonly ExtensionConsentDestination[] {
        return this.consent?.surface.destinations ?? [];
    }

    /** The core's label for the verified package while its consent is showing. */
    public get verifiedPackage(): string | null {
        return this.consent?.surface.verifiedPackage ?? null;
    }

    // #endregion

    // #region Constructors

    /** The review `routed` describes, asking `consent` where it waits on one, chosen as `choice` says. */
    public constructor(
        prompts: WindowPrompts,
        routed: RoutedExtensionReview,
        consent: ConsentQuestion | null,
        choice: ConsentChoice,
    ) {
        this.key = routed.install.installId;
        this.isPreparing = routed.install.stage.isPreparing;
        this.title = routed.display.title;
        this.paragraphs = routed.display.paragraphs;
        this.consent = consent;
        this.choice = choice;
        this.stageKey = `${this.actionId}:${routed.install.stage.tag}`;
        this.buttons = routed.display.actions.map((action) => new PromptButton(prompts, this.actionId, action, choice));
    }

    // #endregion
}

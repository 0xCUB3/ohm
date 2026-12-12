import type {
    ExtensionConsentPrompt,
    FileDestinationPrompt,
    RoutedExtensionReview,
    RoutedPrompt,
} from "@ohm/contracts";

import { ConsentChoice } from "./ConsentChoice.svelte";
import { ExtensionInstallReview } from "./ExtensionInstallReview";
import { PromptPlacement } from "./PromptPlacement";
import type { PromptQuestion } from "./PromptQuestion";
import type { WaitingPermission } from "./WaitingPermission";
import type { WindowPrompts } from "./WindowPrompts.svelte";

// #region Types

/** A download's question where its file goes, which the shell's chooser answers. */
export interface DestinationQuestion {
    readonly promptId: string;
    readonly surface: FileDestinationPrompt;
}

/** An extension install's consent, which its review asks. */
export interface ConsentQuestion {
    readonly promptId: string;
    readonly surface: ExtensionConsentPrompt;
}

// #endregion

/**
 * Where each prompt the core lists for one window shows, oldest first, as
 * one answer of `WindowPromptQueue` places them: the questions the window's
 * sheet asks, one at a time in that order; each page's first permission
 * request, which waits in its Site Controls; the downloads whose file needs
 * a place; and the extension installs the window reviews, in the order
 * they began, each with the consent it asks where it waits on one.
 */
export class PromptPlaces {
    // #region Variables

    /** Every prompt and reviewed install listed, by its id. */
    public readonly listed: ReadonlySet<string>;
    public readonly sheets: readonly PromptQuestion[];
    /** Each page's first waiting permission request, by page. */
    public readonly permissions: ReadonlyMap<string, WaitingPermission>;
    public readonly destinations: readonly DestinationQuestion[];
    public readonly reviews: readonly ExtensionInstallReview[];

    // #endregion

    // #region Constructors

    /** Places `waiting`, the window's prompts oldest first, and `reviewed`, its installs, for the window's `prompts`. */
    public constructor(
        prompts: WindowPrompts,
        waiting: readonly RoutedPrompt[],
        reviewed: readonly RoutedExtensionReview[],
    ) {
        const sheets: PromptQuestion[] = [];
        const permissions = new Map<string, WaitingPermission>();
        const destinations: DestinationQuestion[] = [];
        const consents = new Map<string, ConsentQuestion>();
        for (const routed of waiting)
            new PromptPlacement(prompts, routed.promptId, routed.surface, {
                sheets,
                permissions,
                destinations,
                consents,
            });
        this.listed = new Set([
            ...waiting.map((routed) => routed.promptId),
            ...reviewed.map((routed) => routed.install.installId),
        ]);
        this.sheets = sheets;
        this.permissions = permissions;
        this.destinations = destinations;
        this.reviews = reviewed.map((routed) => {
            const consent = consents.get(routed.install.installId) ?? null;
            // A review that asks nothing yet has nothing to choose; its choice starts once its consent asks.
            const choice = consent
                ? prompts.consentOf(routed.install.installId, consent.promptId, consent.surface.withholds)
                : new ConsentChoice(false, []);
            return new ExtensionInstallReview(prompts, routed, consent, choice);
        });
    }

    // #endregion
}

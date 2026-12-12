import {
    EngineKind,
    ExtensionRemovalQuestion,
    messageOfRejection,
    type Rejection,
    ToastNotice,
} from "@ohm/contracts";

import { CoreAnswer } from "../../core/CoreAnswer.svelte";
import { type ExtensionRemoval as StoreRemoval, ExtensionStore } from "../../ExtensionStore";
import type { Session } from "../../Session";
import { WindowNotices } from "../../WindowNotices";
import { type PromptPlaceLists, PromptPlacement } from "./PromptPlacement";
import type { PromptQuestion } from "./PromptQuestion";
import type { WindowPrompts } from "./WindowPrompts.svelte";

// #region Types

/** One request to remove an extension, which the sheet asks once under its own key. */
interface RemovalRequest {
    readonly key: string;
    readonly removal: StoreRemoval;
}

// #endregion

/**
 * The question whether to remove an extension, which a store listing's
 * Remove button or an extension's menu asks the window's extension store
 * (`ExtensionStore.shared.removal`), as the core words it (`ExtensionRemovalQuestion`)
 * and the Mac's `BrowserExtensionSettingsPane` asks it (lines 69-84): on
 * the window's question sheet, with the core's buttons, whose moves the
 * window's prompts make. A question the core refuses, as one about an
 * extension already gone, is put away unasked.
 */
export class ExtensionRemoval {
    // #region Variables

    private readonly session: Session;
    private readonly prompts: WindowPrompts;
    private readonly answer: CoreAnswer<ExtensionRemovalQuestion>;
    private asked = $state.raw<RemovalRequest | null>(null);
    private requests = 0;
    private readonly question: PromptQuestion | null;

    /** The question the window's sheet asks for the removal, once the core has worded it, or null. */
    public get sheet(): PromptQuestion | null {
        return this.question;
    }

    // #endregion

    // #region Constructors

    /** The removals asked in the window open over `session`, answered through its `prompts`. */
    public constructor(session: Session, prompts: WindowPrompts) {
        this.session = session;
        this.prompts = prompts;
        this.answer = new CoreAnswer(session, () => this.ask());
        this.question = $derived(this.place());
        this.read();
        $effect(() => ExtensionStore.shared.subscribe(() => this.read()));
        $effect(() => this.putAwayRefused(this.answer.refusal));
    }

    // #endregion

    // #region Actions - Answering

    /** Whether the sheet asks the removal `key` names now. */
    public lists(key: string): boolean {
        return this.asked?.key === key;
    }

    /** The person answered the removal `key` names: the store lets go of it, which restates the listing's button. */
    public answered(key: string): void {
        if (this.lists(key)) ExtensionStore.shared.settleRemoval(this.session, false);
    }

    // #endregion

    // #region Actions - Following

    /** Takes the removal the store asks for now. */
    private read(): void {
        const removal = ExtensionStore.shared.removal;
        if (removal === (this.asked?.removal ?? null)) return;
        this.asked = removal ? { key: `ohm-extension-removal-${++this.requests}`, removal } : null;
    }

    private ask(): ExtensionRemovalQuestion | null {
        const removal = this.asked?.removal;
        return removal
            ? ExtensionRemovalQuestion({
                  spaceId: removal.spaceId,
                  engine: EngineKind.chromium,
                  extensionId: removal.extensionId,
              })
            : null;
    }

    /** The question for the removal asked now, once the core has answered for that removal. */
    private place(): PromptQuestion | null {
        const asked = this.asked;
        const surface = this.answer.current;
        const worded = this.answer.answeredQuestion;
        if (!asked || !surface || this.answer.refusal || worded?.extensionId !== asked.removal.extensionId) return null;
        const places: PromptPlaceLists = { sheets: [], permissions: new Map(), destinations: [], consents: new Map() };
        new PromptPlacement(this.prompts, asked.key, surface, places);
        return places.sheets[0] ?? null;
    }

    /** Posts the core's refusal, then puts the removal away. */
    private putAwayRefused(refusal: Rejection | null): void {
        if (!refusal || !this.asked) return;
        WindowNotices.shared.postFailure(messageOfRejection(refusal) ?? ToastNotice.unavailable.text);
        ExtensionStore.shared.settleRemoval(this.session, false);
    }

    // #endregion
}

import type { AddressCompletion, AddressContinuation } from "@ohm/contracts";

import { PaletteContinuationEdit } from "./PaletteContinuationEdit";

// #region Types

/** A native replacement in UTF-16. */
export interface CompletionInsertion {
    readonly text: string;
    readonly start: number;
    readonly end: number;
}

// #endregion

/** Tracks the field's selection and composition as BrowserURLCompletionEditingState does on the Mac. */
export class CompletionEditing {
    // #region Variables

    private proposal: PaletteContinuationEdit | null;
    private text: string;
    private selectionStart: number;
    private selectionEnd: number;
    private composing: boolean;
    private suppressed: boolean;

    /** Whether the DOM still holds marked text. */
    public get isComposing(): boolean {
        return this.composing;
    }

    /** Whether Tab may offer a move for the text at the caret. */
    public get isAtEnd(): boolean {
        return !this.composing && this.selectionStart === this.text.length && this.selectionEnd === this.text.length;
    }

    // #endregion

    // #region Constructors

    /** Starts with an editor that has yet to report its first selection. */
    public constructor() {
        this.proposal = null;
        this.text = "";
        this.selectionStart = 0;
        this.selectionEnd = 0;
        this.composing = false;
        this.suppressed = true;
    }

    // #endregion

    // #region Actions - Editing

    /** Updates DOM facts, comparing committed text by UTF-16 units. */
    public update(text: string, start: number, end: number, composing: boolean): void {
        if (text !== this.text) this.suppressed = text.length < this.text.length;
        this.text = text;
        this.selectionStart = start;
        this.selectionEnd = end;
        this.composing = composing;
    }

    /** Allows the core to rank with a completion for this edit. */
    public canPropose(text: string): boolean {
        return !this.suppressed && this.isAtEnd && text === this.text;
    }

    /** Continues the held proposal locally. */
    public completion(text: string): AddressCompletion | null {
        return this.canPropose(text) ? (this.proposal?.continued(text) ?? null) : null;
    }

    /** Installs the proposal supplied with the latest answer. */
    public offer(continuation: AddressContinuation | null): void {
        this.proposal = continuation ? new PaletteContinuationEdit(continuation) : null;
    }

    /** Suppresses the offer until the next eligible edit. */
    public reject(): void {
        this.suppressed = true;
    }

    /** Returns the insertion or full replacement for the visible completion. */
    public insertion(completion: AddressCompletion): CompletionInsertion {
        const appends = completion.accepted === completion.typed + completion.suffix;
        return {
            text: appends ? completion.suffix : completion.accepted,
            start: appends ? completion.typed.length : 0,
            end: completion.typed.length,
        };
    }

    // #endregion
}

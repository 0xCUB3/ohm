import type { AddressCompletion, AddressContinuation } from "@ohm/contracts";

/** Extends the core's proposal in the native edit, as AddressCompletion+Editing does on the Mac. */
export class PaletteContinuationEdit {
    // #region Variables

    private readonly proposal: AddressCompletion;
    private readonly shown: string;
    private readonly foldedThrough: number;

    // #endregion

    // #region Constructors

    /** Holds the core's completion and its UTF-16 host boundary. */
    public constructor(continuation: AddressContinuation) {
        this.proposal = continuation.completion;
        this.shown = this.proposal.typed + this.proposal.suffix;
        this.foldedThrough = continuation.foldedThrough;
    }

    // #endregion

    // #region Actions - Typing

    /** Returns the remaining suffix when the text still follows the proposal. */
    public continued(text: string): AddressCompletion | null {
        if (!text.startsWith(this.proposal.typed) || text.length >= this.shown.length) return null;
        for (let position = this.proposal.typed.length; position < text.length; position++) {
            if (!this.matches(text, position)) return null;
        }
        return { typed: text, suffix: this.shown.slice(text.length), accepted: this.proposal.accepted };
    }

    private matches(text: string, position: number): boolean {
        const actual = text.charCodeAt(position);
        const expected = this.shown.charCodeAt(position);
        if (actual === expected) return true;
        if (position >= this.foldedThrough || this.isSurrogate(actual) || this.isSurrogate(expected)) return false;
        return text.charAt(position).toLowerCase() === this.shown.charAt(position).toLowerCase();
    }

    private isSurrogate(unit: number): boolean {
        return unit >= 0xd800 && unit <= 0xdfff;
    }

    // #endregion
}

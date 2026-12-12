import { untrack } from "svelte";

import type { AddressCompletion } from "@ohm/contracts";

import type { PaletteInteraction } from "../PaletteInteraction.svelte";
import { PaletteInput } from "./PaletteInput.svelte";

// #region Types

/** What the field is given: the palette it edits, whether it is embedded, and whether it takes the keyboard. */
export interface SearchFieldSource {
    readonly model: PaletteInteraction;
    readonly embedded: boolean;
    readonly takesFocus?: boolean;
}

// #endregion

/**
 * The palette's search field as it stands in the DOM, as the Mac's
 * BrowserCommandPaletteSearchField: its native input handed to the field's
 * editing (`PaletteInput`), the keyboard taken as the palette asks, and the
 * mirror that places the inline completion after the typed text. Make it
 * during the field's initialization.
 */
export class SearchFieldModel {
    // #region Variables

    /** The field's editing, made again for another palette. */
    public readonly field: PaletteInput;

    /** The native input. */
    public native: HTMLInputElement | undefined;

    /** The hidden copy of the typed text, which measures where the completion's suffix starts. */
    public mirror: HTMLSpanElement | undefined;

    /** The inline completion the field shows after the typed text, if any. */
    public readonly completion: AddressCompletion | null;

    /** Whether the field's list shows rows, for assistive technologies. */
    public readonly expanded: boolean;

    // #endregion

    // #region Constructors

    /** Binds the field of `source.model`. */
    public constructor(source: SearchFieldSource) {
        this.field = $derived(new PaletteInput(source.model, source.embedded));
        this.completion = $derived(source.model.completion);
        this.expanded = $derived(source.model.rows.length > 0);
        this.native = $state();
        this.mirror = $state();
        $effect(() => {
            const element = this.native;
            const bound = this.field;
            if (element) return untrack(() => bound.attach(element));
        });
        $effect(() => {
            void this.native;
            const focused = source.takesFocus ?? true;
            const bound = this.field;
            untrack(() => bound.focus(focused));
        });
        $effect(() => {
            void this.completion;
            const shadow = this.mirror;
            untrack(() => this.field.locateSuffix(shadow));
        });
    }

    // #endregion
}

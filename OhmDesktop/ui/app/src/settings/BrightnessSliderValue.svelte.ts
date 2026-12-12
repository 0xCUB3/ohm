import { type BrandColor, ColorEditorLabel } from "@ohm/contracts";

import type { ColorFillDraft } from "./ColorFillDraft.svelte";
import type { ColorSliderValue } from "./ColorSliderValue";

/** OhmColorPopover's Brightness slider, editing the chosen stop of the draft. */
export class BrightnessSliderValue implements ColorSliderValue {
    // #region Variables

    private readonly draft: ColorFillDraft;

    /** The slider's visible and accessible title. */
    public readonly title: string;
    /** Whether to draw a grain overlay on the track. */
    public readonly showsGrain: boolean;

    /** The chosen stop's lightness. */
    public readonly value: number;

    /** The colors the chosen stop wears across its lightness range. */
    public get track(): readonly BrandColor[] {
        return this.draft.brightnessTrack;
    }

    /** The chosen stop's displayed color. */
    public get thumb(): BrandColor {
        return this.draft.chosenColor;
    }

    // #endregion

    // #region Constructors

    /** Edits the stop selected in the popover's draft. */
    public constructor(draft: ColorFillDraft) {
        this.draft = draft;
        this.title = ColorEditorLabel.brightness.text;
        this.value = $derived(draft.chosen.lightness);
        this.showsGrain = false;
    }

    // #endregion

    // #region Actions - Editing

    /** Changes the chosen stop's lightness. */
    public change(value: number): void {
        this.draft.brighten(value);
    }

    // #endregion
}

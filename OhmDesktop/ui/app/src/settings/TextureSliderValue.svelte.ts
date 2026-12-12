import { type BrandColor, ColorEditorLabel } from "@ohm/contracts";

import type { ColorFillDraft } from "./ColorFillDraft.svelte";
import type { ColorSliderValue } from "./ColorSliderValue";
import type { EditedFill } from "./SpaceAppearance/EditedFill";

/** OhmColorPopover's Texture slider, wearing the draft's first color over its whole track. */
export class TextureSliderValue implements ColorSliderValue {
    // #region Variables

    private readonly well: EditedFill;

    /** The slider's visible and accessible title. */
    public readonly title: string;
    /** The first stop's color fills the thumb. */
    public readonly thumb: BrandColor;
    /** The first stop's color lies beneath the grain across the track. */
    public readonly track: readonly BrandColor[];
    /** Whether to draw a grain overlay on the track. */
    public readonly showsGrain: boolean;

    /** The texture strength shown by the well. */
    public get value(): number {
        return this.well.texture ?? 0;
    }

    // #endregion

    // #region Constructors

    /** Edits the well's texture using the first color of its open draft. */
    public constructor(draft: ColorFillDraft, well: EditedFill) {
        this.well = well;
        this.title = ColorEditorLabel.texture.text;
        this.thumb = $derived(draft.fill.colors[0]);
        this.track = $derived([this.thumb, this.thumb]);
        this.showsGrain = true;
    }

    // #endregion

    // #region Actions - Editing

    /** Changes the well's texture strength. */
    public change(value: number): void {
        this.well.changeTexture(value);
    }

    // #endregion
}

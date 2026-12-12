import type { SpaceBranding } from "@ohm/contracts";

import type { SpaceAppearanceModel } from "../SpaceAppearance/SpaceAppearanceModel.svelte";

/**
 * One tile of a Ohm Studio step's gallery, as the Mac's forge draws it: a
 * part or finish by its name, whether the ohm wears it, and the look its
 * tile draws, the galleries' look wearing it. Each kind of choice says how
 * choosing it changes the Space's look.
 */
export abstract class OhmChoice {
    // #region Variables

    public readonly name: string;
    public readonly title: string;
    public readonly selected: boolean;
    /** The look the tile draws: the galleries' look wearing the choice. */
    public readonly tile: SpaceBranding;

    // #endregion

    // #region Constructors

    protected constructor(name: string, title: string, selected: boolean, tile: SpaceBranding) {
        this.name = name;
        this.title = title;
        this.selected = selected;
        this.tile = tile;
    }

    // #endregion

    // #region Abstract Methods

    /** Makes the Space's look wear the choice. */
    public abstract choose(editor: SpaceAppearanceModel): void;

    // #endregion
}

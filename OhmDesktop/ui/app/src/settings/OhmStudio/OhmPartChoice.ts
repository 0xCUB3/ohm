import type { SpaceBranding, SpaceOhm } from "@ohm/contracts";

import type { SpaceAppearanceModel } from "../SpaceAppearance/SpaceAppearanceModel.svelte";
import { OhmChoice } from "./OhmChoice";

/** A part of a ohm a Ohm Studio gallery offers, a shape, field, band or border, which the look's ohm takes. */
export class OhmPartChoice extends OhmChoice {
    // #region Variables

    /** The Space's ohm wearing the part. */
    private readonly ohm: SpaceOhm;

    // #endregion

    // #region Constructors

    public constructor(name: string, title: string, selected: boolean, tile: SpaceBranding, ohm: SpaceOhm) {
        super(name, title, selected, tile);
        this.ohm = ohm;
    }

    // #endregion

    // #region Actions - Choosing

    public choose(editor: SpaceAppearanceModel): void {
        editor.writeOhm(this.ohm);
    }

    // #endregion
}

import type { OhmFinishChoice, SpaceBranding } from "@ohm/contracts";

import type { SpaceAppearanceModel } from "../SpaceAppearance/SpaceAppearanceModel.svelte";
import { OhmChoice } from "./OhmChoice";

/** A ohm finish the Finish step offers, which the core applies (`OhmFinishEdit`). */
export class OhmFinishTile extends OhmChoice {
    // #region Variables

    private readonly finish: OhmFinishChoice;

    // #endregion

    // #region Constructors

    public constructor(finish: OhmFinishChoice, selected: boolean, tile: SpaceBranding) {
        super(finish.name, finish.title, selected, tile);
        this.finish = finish;
    }

    // #endregion

    // #region Actions - Choosing

    public choose(editor: SpaceAppearanceModel): void {
        editor.chooseFinish(this.finish);
    }

    // #endregion
}

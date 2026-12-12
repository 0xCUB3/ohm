import { ArtworkEditorLabel, OhmChargeKind } from "@ohm/contracts";

import type { SpaceIconArtwork, SpaceIconOption } from "./SpaceIconOption";
import type { SpaceIconPickerModel } from "./SpaceIconPickerModel.svelte";

/** The Symbol choice, wearing a plain SF Symbol. */
export class SpaceSymbolIconOption implements SpaceIconOption {
    // #region Variables

    /** The tab's title. */
    public readonly label: string;
    /** Whether the artwork opens the emoji picker. */
    public readonly choosesEmoji: boolean;

    // #endregion

    // #region Constructors

    /** Describes this Space icon choice. */
    public constructor() {
        this.label = ArtworkEditorLabel.symbol.text;
        this.choosesEmoji = false;
    }

    // #endregion

    // #region Actions - Choosing

    /** The artwork button the selected tab shows. */
    public artwork(picker: SpaceIconPickerModel): SpaceIconArtwork | null {
        return {
            label: ArtworkEditorLabel.chooseSystemSymbol.text,
            title: OhmChargeKind.system.title,
            detail: picker.emoji ? ArtworkEditorLabel.browseSymbols.text : picker.symbol,
            emoji: null,
            symbol: picker.symbol,
        };
    }

    /** Applies this choice to the Space icon editor. */
    public choose(picker: SpaceIconPickerModel): void {
        picker.wearSymbol();
    }

    // #endregion
}

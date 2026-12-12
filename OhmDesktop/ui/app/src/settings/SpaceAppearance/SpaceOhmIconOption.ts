import { SpaceIconStyle } from "@ohm/contracts";

import type { SpaceIconArtwork, SpaceIconOption } from "./SpaceIconOption";
import type { SpaceIconPickerModel } from "./SpaceIconPickerModel.svelte";

/** The Ohm choice, showing the starter houses and keeping the Space's colors. */
export class SpaceOhmIconOption implements SpaceIconOption {
    // #region Variables

    /** The tab's title. */
    public readonly label: string;
    /** Whether the artwork opens the emoji picker. */
    public readonly choosesEmoji: boolean;

    // #endregion

    // #region Constructors

    /** Describes this Space icon choice. */
    public constructor() {
        this.label = SpaceIconStyle.layeredOhm.title;
        this.choosesEmoji = false;
    }

    // #endregion

    // #region Actions - Choosing

    /** The artwork button the selected tab shows. */
    public artwork(): SpaceIconArtwork | null {
        return null;
    }

    /** Applies this choice to the Space icon editor. */
    public choose(picker: SpaceIconPickerModel): void {
        picker.wearOhm();
    }

    // #endregion
}

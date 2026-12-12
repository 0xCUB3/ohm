import { ArtworkEditorLabel, OhmChargeKind } from "@ohm/contracts";

import type { SpaceIconArtwork, SpaceIconOption } from "./SpaceIconOption";
import type { SpaceIconPickerModel } from "./SpaceIconPickerModel.svelte";

/** The Emoji choice, opening the picker while the person chooses what to wear. */
export class SpaceEmojiIconOption implements SpaceIconOption {
    // #region Variables

    /** The tab's title. */
    public readonly label: string;
    /** Whether the artwork opens the emoji picker. */
    public readonly choosesEmoji: boolean;

    // #endregion

    // #region Constructors

    /** Describes this Space icon choice. */
    public constructor() {
        this.label = OhmChargeKind.emoji.title;
        this.choosesEmoji = true;
    }

    // #endregion

    // #region Actions - Choosing

    /** The artwork button the selected tab shows. */
    public artwork(picker: SpaceIconPickerModel): SpaceIconArtwork | null {
        return {
            label: ArtworkEditorLabel.chooseEmoji.text,
            title: OhmChargeKind.emoji.title,
            detail: picker.emoji ? ArtworkEditorLabel.changeEmoji.text : ArtworkEditorLabel.chooseFirstEmoji.text,
            emoji: picker.emoji,
            symbol: "face.smiling",
        };
    }

    /** Applies this choice to the Space icon editor. */
    public choose(picker: SpaceIconPickerModel): void {
        picker.beginEmoji();
    }

    // #endregion
}

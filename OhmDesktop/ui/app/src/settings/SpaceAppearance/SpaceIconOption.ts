import type { SpaceIconPickerModel } from "./SpaceIconPickerModel.svelte";

// #region Types

/** The button for an artwork source, or no button for the starter ohm gallery. */
export interface SpaceIconArtwork {
    readonly label: string;
    readonly title: string;
    readonly detail: string;
    readonly emoji: string | null;
    readonly symbol: string;
}

/** One choice in the Space icon type control, which knows how to choose and show itself. */
export interface SpaceIconOption {
    readonly label: string;
    readonly choosesEmoji: boolean;
    artwork(picker: SpaceIconPickerModel): SpaceIconArtwork | null;
    choose(picker: SpaceIconPickerModel): void;
}

// #endregion

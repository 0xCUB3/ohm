export { default as Button } from "./Button.svelte";
export { default as Group } from "./Group.svelte";
export { default as Picker } from "./Picker.svelte";
export { default as Row } from "./Row.svelte";
export { default as Segmented } from "./Segmented.svelte";
export { default as Select } from "./Select.svelte";
export { default as Switch } from "./Switch.svelte";
export { default as Toggle } from "./Toggle.svelte";

// #region Types

export interface Choice<T> {
    readonly value: T;
    readonly label: string;
}

// #endregion

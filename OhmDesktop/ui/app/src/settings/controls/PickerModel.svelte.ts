import type { Snippet } from "svelte";

import type { Choice } from "./index";

// #region Types

/** A setting that takes one of several values and may reset to a default. */
export interface PickerProps<T> {
    readonly title: string | Snippet;
    readonly subtitle?: string | Snippet;
    readonly value: T;
    readonly choices: readonly Choice<T>[];
    readonly onChange: (value: T) => void;
    readonly disabled?: boolean;
    readonly defaultValue?: T;
    readonly same?: (left: T, right: T) => boolean;
}

// #endregion

/** The selection and reset behavior of a controlled Settings picker. */
export class PickerModel<T> {
    // #region Variables

    private readonly props: PickerProps<T>;

    /** The chosen index, or the first option if no choice matches. */
    public readonly index: number;

    /** Whether the picker can restore its default value. */
    public get canReset(): boolean {
        const { defaultValue, value, disabled } = this.props;
        return defaultValue !== undefined && !this.same(value, defaultValue) && !disabled;
    }

    // #endregion

    // #region Constructors

    /** Follows the value and available choices supplied by its owner. */
    public constructor(props: PickerProps<T>) {
        this.props = props;
        this.index = $derived(
            Math.max(
                0,
                props.choices.findIndex((choice) => this.same(choice.value, props.value)),
            ),
        );
    }

    // #endregion

    // #region Actions - Selection

    /** Offers the chosen value and restores the control to the value the owner confirms. */
    public choose(event: Event & { currentTarget: HTMLSelectElement }): void {
        const element = event.currentTarget;
        this.props.onChange(this.props.choices[Number(element.value)].value);
        element.value = String(this.index);
    }

    /** Offers the default value to the picker owner. */
    public reset(): void {
        const { defaultValue } = this.props;
        if (defaultValue !== undefined) this.props.onChange(defaultValue);
    }

    private same(left: T, right: T): boolean {
        const compare = this.props.same ?? Object.is;
        return compare(left, right);
    }

    // #endregion
}

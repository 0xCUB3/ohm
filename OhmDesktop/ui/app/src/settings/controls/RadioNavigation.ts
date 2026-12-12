import { RadioStep } from "./RadioStep";

// #region Types

type RadioKey = KeyboardEvent & { currentTarget: HTMLElement };

interface RadioChoice<T> {
    readonly value: T;
}

// #endregion

/** Arrow navigation from one radio option, wrapping at the group's ends and following it with focus. */
export class RadioNavigation<T> {
    // #region Variables

    private readonly choices: readonly RadioChoice<T>[];
    private readonly index: number;

    // #endregion

    // #region Constructors

    /** Navigates the group starting from this option's position. */
    public constructor(choices: readonly RadioChoice<T>[], index: number) {
        this.choices = choices;
        this.index = index;
    }

    // #endregion

    // #region Actions - Navigation

    /** Adapts the group's existing handler signature to a radio option's navigation. */
    public static handler<T>(
        choices: readonly RadioChoice<T>[],
        index: number,
        choose: (value: T) => void,
    ): (event: RadioKey) => void {
        const navigation = new RadioNavigation(choices, index);
        return (event) => navigation.move(event, choose);
    }

    /** Selects and focuses the option the pressed arrow moves to. */
    public move(event: RadioKey, choose: (value: T) => void): void {
        const step = RadioStep.named(event.key);
        const count = this.choices.length;
        if (!step || count === 0) return;
        event.preventDefault();
        const next = (this.index + step.offset + count) % count;
        choose(this.choices[next].value);
        event.currentTarget.parentElement?.querySelectorAll<HTMLElement>('[role="radio"]')[next]?.focus();
    }

    // #endregion
}

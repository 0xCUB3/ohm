import type { SettingsNumberControl, SettingsNumberTarget, SettingsPageContentAnswer } from "@ohm/contracts";

import type { SettingsPageModel } from "./SettingsPageModel.svelte";

// #region Types

/** A number the person picked and what it sets, waiting to be sent. */
interface PickedNumber {
    readonly target: SettingsNumberTarget;
    readonly value: number;
}

// #endregion

/**
 * One row's slider (`SettingsNumberControl`), as the Mac's
 * `OhmSettingSlider`: the value the person holds while they drag, and until
 * the core answers the value they let go of, else the core's; its readout,
 * which is the core's for the listed value nearest it, so it follows the thumb
 * in the same frame without asking the core or writing text; and the picked
 * numbers, sent at most once a frame with never more than one in flight, the
 * latest one winning. A number the core refuses puts the core's value back.
 */
export class SettingsSlider {
    // #region Variables

    private readonly page: SettingsPageModel;
    private held = $state<number | null>(null);
    private holding = $state(false);
    private committing = $state(false);
    private settledOn = $state.raw<SettingsPageContentAnswer | null>(null);
    private waiting: PickedNumber | null = null;
    private sending = false;
    private frame: number | null = null;

    // #endregion

    // #region Constructors

    public constructor(page: SettingsPageModel) {
        this.page = page;
    }

    // #endregion

    // #region Actions - Showing

    /**
     * The value the slider shows: the one the person holds, or let go of
     * while the page still shows the answer from before it, else the core's.
     */
    public value(control: SettingsNumberControl): number {
        const held = this.held;
        const showsHeld = this.holding || this.committing || this.page.content === this.settledOn;
        return held !== null && showsHeld ? held : control.value;
    }

    /** The readout of the value shown: the core's for the listed value nearest it, half an interval rounding up. */
    public readout(control: SettingsNumberControl): string {
        const value = Math.min(Math.max(this.value(control), control.minimum), control.maximum);
        const index = Math.round((value - control.minimum) / control.readoutInterval);
        return control.readouts[index] ?? control.readout;
    }

    /** How far along its track the value shown lies, which the track fills up to. */
    public filled(control: SettingsNumberControl): string {
        return `${(100 * (this.value(control) - control.minimum)) / (control.maximum - control.minimum)}%`;
    }

    // #endregion

    // #region Actions - Dragging

    /** The person pressed the thumb or the track. */
    public grab(): void {
        this.holding = true;
    }

    /** The person moved the slider to `value`, which shows at once and is sent with the next frame. */
    public pick(control: SettingsNumberControl, value: number): void {
        this.held = value;
        this.committing = true;
        this.waiting = { target: control.target, value };
        this.frame ??= requestAnimationFrame(() => this.flush());
    }

    /** The person let go. */
    public release(): void {
        this.holding = false;
    }

    private flush(): void {
        this.frame = null;
        const picked = this.waiting;
        if (this.sending || picked === null) return;
        this.waiting = null;
        this.sending = true;
        void this.page.commits.setNumber(picked.target, picked.value).then((accepted) => this.sent(accepted));
    }

    private sent(accepted: boolean): void {
        this.sending = false;
        if (this.waiting !== null) {
            this.frame ??= requestAnimationFrame(() => this.flush());
            return;
        }
        this.committing = false;
        this.settledOn = accepted ? this.page.content : null;
        if (!accepted) this.held = null;
    }

    // #endregion
}

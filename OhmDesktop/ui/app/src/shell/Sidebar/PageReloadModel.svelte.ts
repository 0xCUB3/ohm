import { motion } from "@ohm/design";

import { Timed } from "../../animation/Timed";

/** The delayed stop symbol and two-phase tap feedback of BrowserReloadControl. */
export class PageReloadModel {
    // #region Variables

    private readonly source: { readonly isLoading: boolean; reloadOrStop(): void };
    private readonly loading = $derived.by(() => this.source.isLoading);
    private showsStop = $state(false);
    private turning = $state(false);

    public icon: HTMLSpanElement | undefined = $state();
    public readonly symbol = $derived(this.showsStop && !this.turning ? "xmark" : "arrow.clockwise");

    // #endregion

    // #region Constructors

    public constructor(source: { readonly isLoading: boolean; reloadOrStop(): void }) {
        this.source = source;
        $effect(() => {
            if (!this.loading) {
                this.showsStop = false;
                return;
            }
            const timeout = setTimeout(() => (this.showsStop = true), motion.stopSymbolDelay);
            return () => clearTimeout(timeout);
        });
        $effect(() => {
            if (Timed.reducesMotion()) this.icon?.getAnimations().forEach((animation) => animation.cancel());
        });
    }

    // #endregion

    // #region Actions - Reload

    public activate(): void {
        if (!this.source.isLoading && !Timed.reducesMotion()) this.turn();
        this.source.reloadOrStop();
    }

    private turn(): void {
        const icon = this.icon;
        if (!icon) return;
        const out = Timed.of(motion.reloadTurnOut);
        const back = Timed.of(motion.reloadTurnIn);
        const duration = out.duration + back.duration;
        const prior = icon.getAnimations();
        this.turning = true;
        const turn = icon.animate(
            [
                { transform: "rotate(0turn)", easing: out.css },
                { transform: "rotate(0.25turn)", offset: out.duration / duration, easing: back.css },
                { transform: "rotate(0turn)" },
            ],
            { duration },
        );
        for (const animation of prior) animation.cancel();
        const settle = (): void => {
            if (!icon.getAnimations().some((animation) => animation !== turn)) this.turning = false;
        };
        void turn.finished.then(settle, settle);
    }

    // #endregion
}

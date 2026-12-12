import { untrack } from "svelte";

import { motion } from "@ohm/design";

import { SpringAnimation } from "../animation/SpringAnimation";
import { Timed } from "../animation/Timed";
import type { SetupPage } from "./SetupPages";
import type { SetupWindowModel } from "./SetupWindowModel.svelte";

// #region Types

interface SetupPageSeat {
    readonly page: SetupPage;
    readonly position: number;
}

// #endregion

/** The Setup pages move together on one strip, as in BrowserSetupPageStack. */
export class SetupPageMotion {
    // #region Variables

    public readonly shown: SetupPage | null;
    public pages = $state.raw<readonly SetupPageSeat[]>([]);
    private position = 0;
    private readonly cameBack: () => boolean;

    // #endregion

    // #region Constructors

    public constructor(page: () => SetupPage | null, cameBack: () => boolean, window: SetupWindowModel) {
        this.shown = $derived(page());
        this.cameBack = cameBack;
        $effect.pre(() => {
            if (this.shown?.landing !== false) return;
            const focused = document.activeElement?.closest(".setup-landing");
            if (focused && window.root?.contains(focused)) window.root.focus({ preventScroll: true });
        });
    }

    // #endregion

    // #region Actions - Moving

    /** Keeps previous pages mounted and inert as the strip reverses or continues. */
    public attach(element: HTMLElement): () => void {
        const spring = new SpringAnimation(element);
        $effect(() => {
            const page = this.shown;
            const step = this.cameBack() ? -1 : 1;
            const timing = Timed.reducesMotion() ? null : motion.onboardingStep;
            if (page) untrack(() => this.show(page, step, spring, element, timing));
        });
        return () => spring.cancel();
    }

    private show(
        page: SetupPage,
        step: number,
        spring: SpringAnimation,
        element: HTMLElement,
        timing: typeof motion.onboardingStep | null,
    ): void {
        const known = this.pages.find((seat) => seat.page.key === page.key);
        if (known?.page === page && timing) return;
        if (known) {
            this.position = known.position;
            this.pages = this.pages.map((seat) => (seat === known ? { page, position: known.position } : seat));
        } else {
            if (this.pages.length) this.position += step;
            this.pages = [
                ...this.pages.filter((seat) => seat.position !== this.position),
                { page, position: this.position },
            ];
        }
        spring.follow(
            timing,
            [this.position],
            ([position]) => ({ translate: this.translation(position) }),
            ([position]) => (element.style.translate = this.translation(position)),
            () => (this.pages = this.pages.filter((seat) => seat.page.key === page.key)),
        );
    }

    private translation(position: number): string {
        return -position * 100 + "%";
    }

    // #endregion
}

import type { Spring } from "@ohm/design";

import { SpringAnimation } from "../animation/SpringAnimation";

// #region Types

export interface WheelPosition {
    readonly x: number;
    readonly y: number;
}

// #endregion

/** Moves a wheel handle on OhmColorWheel's color spring or directly under the pointer. */
export class ColorWheelHandleTravel {
    // #region Variables

    private readonly element: HTMLElement;
    private readonly spring: SpringAnimation;

    // #endregion

    // #region Constructors

    public constructor(element: HTMLElement) {
        this.element = element;
        this.spring = new SpringAnimation(element);
    }

    // #endregion

    // #region Actions - Travel

    /** Color choices retarget the spring. A captured drag takes the handle directly. */
    public follow(next: WheelPosition, timing: Spring | null): void {
        this.spring.follow(
            timing,
            [next.x, next.y],
            ([x, y]) => ({ translate: this.translation(x, y) }),
            ([x, y]) => (this.element.style.translate = this.translation(x, y)),
        );
    }

    public stop(): void {
        this.spring.cancel();
    }

    private translation(x: number, y: number): string {
        return x + "px " + y + "px";
    }

    // #endregion
}

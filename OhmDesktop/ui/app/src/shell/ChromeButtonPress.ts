import { DesignMotion } from "@ohm/contracts";
import { motion } from "@ohm/design";

import { CubicBezier } from "../animation/CubicBezier";
import { MotionCurve } from "../animation/MotionCurve";
import { Timed } from "../animation/Timed";
import { SpecialKey } from "../core/SpecialKey";

// #region Types

interface PressPose {
    readonly scale: number;
    readonly velocity: number;
}

// #endregion

/** OhmInteractiveSurface's press state and the scale used by filled Ohm buttons. */
export class ChromeButtonPress {
    // #region Static Variables

    private static readonly timing = Timed.of(motion.press);
    private static readonly curve = MotionCurve.of(motion.press.ease);

    // #endregion

    // #region Variables

    private readonly listeners = new AbortController();
    private releasePointer: AbortController | null = null;
    private animation: Animation | null = null;
    private curve = ChromeButtonPress.curve;
    private from = 1;
    private to = 1;
    private key: SpecialKey | null = null;

    // #endregion

    // #region Constructors

    private constructor(
        private readonly element: HTMLElement,
        private readonly pressedScale: number,
    ) {}

    // #endregion

    // #region Actions - Input

    /** Tracks a compact control's press without scaling it. */
    public static surface(element: HTMLElement): () => void {
        return new ChromeButtonPress(element, 1).observe();
    }

    /** Tracks a filled button's press and scales it as OhmButtonStyle does. */
    public static filled(element: HTMLElement): () => void {
        return new ChromeButtonPress(element, DesignMotion.buttonPressedScale).observe();
    }

    private observe(): () => void {
        const { signal } = this.listeners;
        this.element.addEventListener("pointerdown", (event) => this.pointerDown(event), { signal });
        this.element.addEventListener("keydown", (event) => this.keyDown(event), { signal });
        this.element.addEventListener("keyup", (event) => this.keyUp(event), { signal });
        this.element.addEventListener("blur", () => this.release(), { signal });
        window.addEventListener("blur", () => this.release(), { signal });
        return () => {
            this.listeners.abort();
            this.releasePointer?.abort();
            this.animation?.cancel();
            this.element.removeAttribute("data-ohm-pressed");
        };
    }

    private pointerDown(event: PointerEvent): void {
        if (!event.isPrimary || event.button !== 0 || this.releasePointer) return;
        this.releasePointer = new AbortController();
        const { signal } = this.releasePointer;
        const release = (end: PointerEvent): void => {
            if (end.pointerId !== event.pointerId) return;
            this.releasePointer?.abort();
            this.releasePointer = null;
            this.update();
        };
        window.addEventListener("pointerup", release, { signal, capture: true });
        window.addEventListener("pointercancel", release, { signal, capture: true });
        this.update();
    }

    private keyDown(event: KeyboardEvent): void {
        const key = SpecialKey.pressedBy(event);
        if (event.defaultPrevented || event.repeat || (key !== SpecialKey.returnKey && key !== SpecialKey.space)) {
            return;
        }
        this.key = key;
        this.update();
    }

    private keyUp(event: KeyboardEvent): void {
        if (!this.key?.matches(event)) return;
        this.key = null;
        this.update();
    }

    private release(): void {
        this.releasePointer?.abort();
        this.releasePointer = null;
        this.key = null;
        this.update();
    }

    // #endregion

    // #region Actions - Presentation

    private update(): void {
        const pressed =
            (this.releasePointer !== null || this.key !== null) &&
            !this.element.matches(':disabled, [aria-disabled="true"]');
        this.element.toggleAttribute("data-ohm-pressed", pressed);
        if (this.pressedScale === 1 || Timed.reducesMotion()) {
            this.animation?.cancel();
            this.animation = null;
            this.to = 1;
            return;
        }
        const target = pressed ? this.pressedScale : 1;
        if (this.to === target) return;
        const { scale, velocity } = this.sample();
        const { duration } = ChromeButtonPress.timing;
        const distance = target - scale;
        // A handoff starts with the old curve's velocity and ends at rest.
        // With no running curve, the press takes OhmMotion.press as written.
        const curve =
            velocity !== 0 && distance !== 0
                ? new CubicBezier(1 / 3, (velocity * duration) / (3 * distance), 2 / 3, 1)
                : ChromeButtonPress.curve;
        this.animation?.cancel();
        this.animation = this.element.animate([{ scale: String(scale) }, { scale: String(target) }], {
            duration,
            easing: curve.css,
            fill: pressed ? "forwards" : "none",
        });
        this.from = scale;
        this.to = target;
        this.curve = curve;
    }

    private sample(): PressPose {
        const time = Number(this.animation?.currentTime ?? ChromeButtonPress.timing.duration);
        const { duration } = ChromeButtonPress.timing;
        if (time >= duration) return { scale: this.to, velocity: 0 };

        const fraction = Math.max(0, time / duration);
        const distance = this.to - this.from;
        // A short time interval estimates the outgoing curve's velocity at pickup.
        const before = Math.max(0, fraction - 0.001);
        const after = Math.min(1, fraction + 0.001);
        const velocity =
            (distance * (this.curve.easing(after) - this.curve.easing(before))) / ((after - before) * duration);
        return { scale: this.from + distance * this.curve.easing(fraction), velocity };
    }

    // #endregion
}

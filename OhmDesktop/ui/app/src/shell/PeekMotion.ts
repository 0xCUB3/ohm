import type { TransitionConfig } from "svelte/transition";

import { DesignMotion } from "@ohm/contracts";
import { motion, type Spring, type SpringCurve, SpringMotion } from "@ohm/design";

import { Timed } from "../animation/Timed";
import type { WindowAppearance } from "../appearance/WindowAppearance.svelte";
import type { Peek } from "./WindowPeek.svelte";

// #region Types

interface PeekFlight {
    readonly animation: Animation;
    readonly frames: readonly (readonly number[])[];
    readonly curves: readonly SpringCurve[];
    readonly interval: number;
}

interface PeekSample {
    readonly pose: readonly number[];
    readonly velocity: readonly number[];
}

interface ScrimFlight {
    readonly animation: Animation;
    readonly curve: SpringCurve;
}

// #endregion

/** BrowserTransientMotion's source-frame flight, with the native page laid out at its resting size. */
export class PeekMotion {
    // #region Static Variables

    private static readonly frameInterval = 1000 / 120;
    private static readonly initialScale = 0.08;
    private static readonly returnScale = 0.005;
    private static readonly minimumScale = 0.001;
    private static readonly settlingFactor = 2;
    private static readonly fadeFactor = 0.92;
    private static readonly rest = [0, 0, 1, 1, 1];
    private static readonly presented = new WeakSet<Peek>();
    private static readonly settledPulls = new WeakSet<Peek>();
    private static readonly scrim: Spring = {
        type: "spring",
        visualDuration: DesignMotion.peekScrim.durationMilliseconds / 1000,
        bounce: DesignMotion.peekScrim.bounce ?? 0,
    };

    // #endregion

    // #region Variables

    private readonly appearance: WindowAppearance;
    private flight: PeekFlight | undefined;
    private scrimFlight: ScrimFlight | undefined;
    private pullSample: PeekSample | undefined;
    private didArrive = false;
    private readonly peek: Peek;
    private readonly canReturn: () => boolean;
    private readonly arrived: () => void;

    public readonly enter: (node: Element) => TransitionConfig;
    public readonly leave: (node: Element) => TransitionConfig;

    private get length(): number {
        return this.appearance.current.peekOpenLength;
    }

    private get travel(): Spring {
        return {
            type: "spring",
            visualDuration: this.length / 1000,
            bounce: DesignMotion.peekTravel.bounce ?? 0,
        };
    }

    private get snaps(): boolean {
        return Timed.reducesMotion() || this.length === 0;
    }

    // #endregion

    // #region Constructors

    public constructor(appearance: WindowAppearance, peek: Peek, canReturn: () => boolean, arrived: () => void) {
        this.appearance = appearance;
        this.peek = peek;
        this.canReturn = canReturn;
        this.arrived = arrived;
        this.enter = (node) => this.open(node);
        this.leave = (node) => this.close(node);
    }

    // #endregion

    // #region Actions - Moving

    private open(node: Element): TransitionConfig {
        if (node.parentElement && !this.peek.pull?.dragging) node.parentElement.inert = false;
        if (PeekMotion.presented.has(this.peek) || this.snaps) {
            PeekMotion.presented.add(this.peek);
            this.completeArrival();
            return { duration: 0 };
        }
        PeekMotion.presented.add(this.peek);
        if (this.peek.pull) return { duration: 0 };
        this.dim(node, true, PeekMotion.scrim);
        const origin = this.sourcePose(node, PeekMotion.initialScale, 1);
        const duration = this.length * PeekMotion.settlingFactor;
        this.fly(node, PeekMotion.rest, this.travel, duration, origin);
        return { duration };
    }

    /** Places the floating card beneath the pointer until it is let go. */
    public followPull(node: HTMLElement): void {
        const pull = this.peek.pull;
        if (!pull || PeekMotion.settledPulls.has(this.peek)) return;
        if (!pull.dragging) PeekMotion.settledPulls.add(this.peek);
        if (this.snaps) {
            node.style.transform = "";
            this.pullSample = undefined;
            if (!pull.dragging) this.completeArrival();
            return;
        }
        const [left, top, width, height] = this.restingBox(node);
        const pose = [pull.x - left - width / 2, pull.y - top - height / 2, pull.scale, pull.scale, 1];
        this.pullSample = { pose, velocity: pull.velocity };
        if (pull.dragging) {
            node.style.transform = this.keyframe(pose).transform?.toString() ?? "";
            return;
        }
        this.dim(node, true, PeekMotion.scrim);
        this.fly(node, PeekMotion.rest, this.travel, this.length * PeekMotion.settlingFactor, pose);
        node.style.transform = "";
        this.pullSample = undefined;
    }

    private close(node: Element): TransitionConfig {
        if (node.parentElement) node.parentElement.inert = true;
        if (!this.canReturn() || this.snaps) return { duration: 0 };
        (node as HTMLElement).dataset.returning = "";
        const duration = this.length * PeekMotion.settlingFactor;
        const target = this.sourcePose(node, PeekMotion.returnScale, 0);
        this.dim(node, false, motion.peekDismissal);
        this.fly(node, target, this.travel, duration, PeekMotion.rest, this.length * PeekMotion.fadeFactor);
        (node as HTMLElement).style.transform = "";
        this.pullSample = undefined;
        return { duration };
    }

    /** Moves the preview surface to the new tab's page and undims its surroundings. */
    public promote(
        stack: HTMLElement,
        card: HTMLElement,
        destination: DOMRect,
        row: HTMLElement | null,
    ): Animation | null {
        if (!card.offsetWidth || !card.offsetHeight) return null;
        const [x, y, width, height] = this.restingBox(stack);
        const sx = destination.width / card.offsetWidth;
        const sy = destination.height / card.offsetHeight;
        const dx = destination.left - x - width / 2 - (card.offsetLeft - width / 2) * sx;
        const dy = destination.top - y - height / 2 - (card.offsetTop - height / 2) * sy;
        const target = [dx, dy, sx, sy, 1];
        if (this.snaps) {
            this.flight?.animation.cancel();
            stack.animate([this.keyframe(target)], { duration: 0, fill: "both" });
            stack.querySelector(".peek-bar")?.animate([{ opacity: 0 }], { duration: 0, fill: "both" });
            stack.parentElement?.querySelector(".peek-scrim")?.animate([{ opacity: 0 }], { duration: 0, fill: "both" });
            return null;
        }
        const timing = motion.peekDismissal;
        const { duration, css } = Timed.of(timing);
        const flight = this.fly(stack, target, timing, duration, PeekMotion.rest);
        const startTime = flight.startTime ?? document.timeline.currentTime;
        flight.startTime = startTime;
        this.dim(stack, false, timing, startTime);
        for (const element of [stack.querySelector(".peek-bar"), row]) {
            if (!element?.isConnected) continue;
            const opacity = element === row ? [0, 1] : [1, 0];
            const animation = element.animate(
                opacity.map((value) => ({ opacity: value })),
                {
                    duration,
                    easing: css,
                    fill: element === row ? "backwards" : "both",
                },
            );
            animation.startTime = startTime;
        }
        return flight;
    }

    private sourcePose(node: Element, scale: number, opacity: number): readonly number[] {
        const [left, top, width, height] = this.restingBox(node);
        const bounds = node.parentElement?.getBoundingClientRect();
        const source = this.peek.source;
        const x = source ? source.x + source.width / 2 : bounds ? bounds.left + bounds.width / 2 : left + width / 2;
        const y = source ? source.y + source.height / 2 : bounds ? bounds.top + bounds.height / 2 : top + height / 2;
        const sx = source?.width && width ? source.width / width : scale;
        const sy = source?.height && height ? source.height / height : scale;
        return [x - left - width / 2, y - top - height / 2, sx, sy, opacity];
    }

    private restingBox(node: Element): readonly number[] {
        const bounds = node.getBoundingClientRect();
        const frame = node as HTMLElement;
        const pose = this.current()?.pose ?? PeekMotion.rest;
        return [
            bounds.left - pose[0] + (bounds.width - frame.offsetWidth) / 2,
            bounds.top - pose[1] + (bounds.height - frame.offsetHeight) / 2,
            frame.offsetWidth,
            frame.offsetHeight,
        ];
    }

    private current(): PeekSample | undefined {
        const flight = this.flight;
        if (!flight) return this.pullSample;
        const { animation, frames, curves, interval } = flight;
        const time = Number(animation.currentTime ?? 0);
        const last = frames.length - 1;
        const frame = Math.min(last, Math.max(0, time / interval));
        const index = Math.floor(frame);
        const next = frames[Math.min(last, index + 1)];
        return {
            pose: frames[index].map((value, channel) => value + (next[channel] - value) * (frame - index)),
            velocity: curves.map((curve) => (frame === last ? 0 : curve.velocity(time / 1000))),
        };
    }

    private fly(
        node: Element,
        target: readonly number[],
        spring: Spring,
        duration: number,
        fallback: readonly number[],
        fade = 0,
    ): Animation {
        const current = this.current();
        const from = current?.pose ?? fallback;
        const curves = target.map((to, index) =>
            SpringMotion.travel(spring, to - from[index], current?.velocity[index] ?? 0),
        );
        const count = Math.ceil(duration / PeekMotion.frameInterval);
        const interval = duration / count;
        const frames = Array.from({ length: count + 1 }, (_, index) => {
            if (index === count) return target;
            const elapsed = index * interval;
            const frame = curves.map((curve, channel) => from[channel] + curve.position(elapsed / 1000));
            if (fade) frame[4] = from[4] * Math.max(0, 1 - elapsed / fade);
            frame[2] = Math.max(PeekMotion.minimumScale, frame[2]);
            frame[3] = Math.max(PeekMotion.minimumScale, frame[3]);
            return frame;
        });
        this.flight?.animation.cancel();
        const animation = node.animate(
            frames.map((frame) => this.keyframe(frame)),
            { duration, fill: "both" },
        );
        this.flight = { animation, frames, curves, interval };
        // An open card at rest keeps no transform, so it remains responsive to the window's layout.
        if (target === PeekMotion.rest)
            animation.onfinish = () => {
                if (this.flight?.animation !== animation) return;
                this.flight = undefined;
                animation.cancel();
                this.completeArrival();
            };
        return animation;
    }

    private completeArrival(): void {
        if (this.didArrive) return;
        this.didArrive = true;
        this.arrived();
    }

    private keyframe([x, y, sx, sy, opacity]: readonly number[]): Keyframe {
        return { transform: `translate(${x}px, ${y}px) scale(${sx}, ${sy})`, opacity };
    }

    private dim(
        stack: Element,
        open: boolean,
        spring: Spring,
        startTime: Animation["startTime"] = document.timeline.currentTime,
    ): void {
        const scrim = stack.parentElement?.querySelector(".peek-scrim");
        if (!scrim) return;
        const from = open ? 0 : Number(getComputedStyle(scrim).opacity);
        const to = open ? 1 : 0;
        const prior = this.scrimFlight;
        const seconds = Number(prior?.animation.currentTime ?? 0) / 1000;
        const progress = prior?.animation.effect?.getComputedTiming().progress;
        const velocity = prior && progress != null && progress < 1 ? prior.curve.velocity(seconds) : 0;
        const curve = SpringMotion.travel(spring, to - from, velocity);
        const { duration } = Timed.of(spring);
        const count = Math.ceil(duration / PeekMotion.frameInterval);
        const frames = Array.from({ length: count + 1 }, (_, index) => ({
            opacity:
                index === count
                    ? to
                    : Math.min(1, Math.max(0, from + curve.position((index * duration) / count / 1000))),
        }));
        prior?.animation.cancel();
        const animation = scrim.animate(frames, { duration, fill: "both" });
        animation.startTime = startTime;
        this.scrimFlight = { animation, curve };
    }

    // #endregion
}

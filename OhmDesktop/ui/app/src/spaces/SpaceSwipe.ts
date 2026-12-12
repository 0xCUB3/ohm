import { AdjacentDirection } from "@ohm/contracts";
import type { ShellWheel } from "@ohm/core-client";

import type { SpacePager } from "./SpacePager";
import { SwipeAxis } from "./SwipeAxis";
import type { TouchpadPhases } from "./TouchpadPhases";

/** Follows a touchpad's phased or quiet-ended swipe, as the Mac's SpacePagerGesture. */
export class SpaceSwipe {
    // #region Static Variables

    private static readonly quiet = 0.12;
    private static readonly burstGap = 0.35;
    /** How far back the fingers' speed is measured, as the Mac's SpacePagerGesture measures it. */
    private static readonly velocityWindow = 0.08;

    /** How long Chromium holds the touchpad's end back for momentum. */
    private static readonly endHeldBack = 0.1;

    /** The blink::WebMouseWheelEvent flags carried by the shell wheel event. */
    private static readonly phase = { began: 1, changed: 4, ended: 8, cancelled: 16, mayBegin: 32 };

    // #endregion

    // #region Variables

    /** Where a swipe may begin: inside the sidebar's gesture area, for a place in the interface. */
    private readonly area: HTMLElement;
    private readonly pager: SpacePager;
    private readonly phases: TouchpadPhases;
    private axis = SwipeAxis.ignored;
    private tracking = false;
    private samples: { time: number; position: number }[] = [];
    private position = 0;
    private accumulatedX = 0;
    private accumulatedY = 0;
    private lastTime = -Infinity;
    private phaseBegan = -Infinity;
    private quietPhase = -Infinity;
    private lastPhaseAt = -Infinity;
    private stepped = false;
    private timer = 0;

    // #endregion

    // #region Constructors

    /** Follows the pager's gestures in the sidebar's input area. */
    public constructor(pager: SpacePager, phases: TouchpadPhases, area: HTMLElement) {
        this.pager = pager;
        this.phases = phases;
        this.area = area;
    }

    // #endregion

    // #region Actions - Input

    /** Starts listening and returns the sidebar's teardown for these listeners. */
    public listen(): () => void {
        const onWheel = (event: WheelEvent): void => {
            if (event.ctrlKey || !this.accepts(event.target instanceof Element ? event.target : null)) return;
            if (this.handle(event)) event.preventDefault();
        };
        this.area.addEventListener("wheel", onWheel, { passive: false });
        const stopPhases = this.phases.subscribe((wheel) => this.phased(wheel));
        return () => {
            this.area.removeEventListener("wheel", onWheel);
            stopPhases();
            this.dispose();
        };
    }

    private accepts(target: Element | null): boolean {
        // The Space switcher's wheel scrolls its own ohms.
        return !!target && this.area.contains(target) && !target.closest(".space-strip, .sidebar-widget-deck");
    }

    /**
     * Takes a touchpad event with its phases, as SpacePagerGesture takes an
     * NSEvent: a begun gesture over the sidebar decides its axis on its first
     * motion, a horizontal one tracks every change, and its end or the start of
     * its momentum releases it.
     */
    private phased(wheel: ShellWheel): void {
        this.lastPhaseAt = performance.now();
        if (wheel.momentumPhase !== 0) {
            // Momentum means the fingers have lifted: the swipe ends at their own
            // speed, and the momentum after it moves nothing.
            if (this.tracking && wheel.momentumPhase & SpaceSwipe.phase.began) this.release(wheel.time, false);
            return;
        }
        if (wheel.phase & SpaceSwipe.phase.mayBegin) return;
        if (wheel.phase & SpaceSwipe.phase.began) {
            const inside = this.accepts(document.elementFromPoint(wheel.x, wheel.y));
            const continues = inside && wheel.time - this.quietPhase <= SpaceSwipe.quiet;
            this.phaseBegan = wheel.time;
            if (continues) {
                if (this.tracking) this.move(wheel.deltaX, wheel.time);
                return;
            }
            this.finishTracking();
            this.axis = inside ? SwipeAxis.undecided : SwipeAxis.ignored;
            this.accumulatedX = 0;
            this.accumulatedY = 0;
            this.position = 0;
            this.samples = [{ time: wheel.time, position: 0 }];
        }
        if (wheel.phase & (SpaceSwipe.phase.ended | SpaceSwipe.phase.cancelled)) {
            const cancelled = (wheel.phase & SpaceSwipe.phase.cancelled) !== 0;
            if (!cancelled && this.axis.claimsWheel && wheel.time === this.phaseBegan) {
                // Some precise wheels supply a begin/end pair per packet.
                // A pair with no elapsed gesture time ends on quiet, like
                // an unphased wheel, so the next packet can continue it.
                this.quietPhase = wheel.time;
                if (this.tracking) this.endWhenQuiet();
                return;
            }
            if (this.tracking) {
                if (wheel.deltaX !== 0) this.move(wheel.deltaX, wheel.time);
                // Chromium holds a lift's end back to see whether momentum follows,
                // then sends it stamped as it goes, so the fingers left that much earlier.
                const lifted = Math.max(this.samples.at(-1)?.time ?? wheel.time, wheel.time - SpaceSwipe.endHeldBack);
                this.release(lifted, cancelled);
            }
            this.quietPhase = -Infinity;
            this.axis = SwipeAxis.ignored;
            return;
        }
        if (!(wheel.phase & (SpaceSwipe.phase.began | SpaceSwipe.phase.changed))) return;
        if (wheel.phase & SpaceSwipe.phase.changed) {
            clearTimeout(this.timer);
            this.quietPhase = -Infinity;
        }
        if (!this.axis.acceptsMotion) return;
        if (this.axis.canChoose) {
            this.accumulatedX += wheel.deltaX;
            this.accumulatedY += wheel.deltaY;
            if (this.accumulatedX === 0 && this.accumulatedY === 0) return;
            if (Math.abs(this.accumulatedX) <= Math.abs(this.accumulatedY)) {
                this.axis = SwipeAxis.ignored;
                return;
            }
            if (this.pager.reducesMotion) {
                // Without motion a swipe steps once, as a wheel's notch does.
                this.axis = SwipeAxis.horizontal;
                this.pager.stepTowards(this.accumulatedX > 0 ? AdjacentDirection.next : AdjacentDirection.previous);
                return;
            }
            if (!this.pager.beginTracking()) {
                this.axis = SwipeAxis.ignored;
                return;
            }
            this.axis = SwipeAxis.horizontal;
            this.tracking = true;
            this.move(this.accumulatedX, wheel.time);
            return;
        }
        if (this.tracking) this.move(wheel.deltaX, wheel.time);
    }

    /** Takes a wheel event over the sidebar; true when it moved Spaces, or belongs to a swipe that did, and the event is spent. */
    private handle(event: WheelEvent): boolean {
        const precise = this.isPrecise(event);
        // Real phases drive a touchpad's swipe when the shell supplies them.
        // Wheels presented only as DOM events still use the quiet-time path.
        if (this.phases.available && performance.now() - this.lastPhaseAt <= SpaceSwipe.quiet * 1000)
            return this.axis.claimsWheel;
        const time = event.timeStamp / 1000;
        if (time - this.lastTime > (precise ? SpaceSwipe.quiet : SpaceSwipe.burstGap) && !this.tracking) {
            this.axis = SwipeAxis.undecided;
            this.accumulatedX = 0;
            this.accumulatedY = 0;
            this.stepped = false;
        }
        this.lastTime = time;
        // Content moves with the fingers: a swipe to the left brings the next Space in.
        const dx = event.deltaMode === 1 ? event.deltaX * 16 : event.deltaX;
        const dy = event.deltaMode === 1 ? event.deltaY * 16 : event.deltaY;
        if (!this.axis.acceptsMotion) return false;
        if (this.axis.canChoose) {
            this.accumulatedX += dx;
            this.accumulatedY += dy;
            const distance = precise ? 8 : 0.25;
            if (
                Math.abs(this.accumulatedY) >= distance &&
                Math.abs(this.accumulatedY) >= Math.abs(this.accumulatedX) * 1.35
            ) {
                this.axis = SwipeAxis.ignored;
                return false;
            }
            if (
                Math.abs(this.accumulatedX) < distance ||
                Math.abs(this.accumulatedX) < Math.abs(this.accumulatedY) * 1.35
            )
                return false;
            this.axis = SwipeAxis.horizontal;
            if (precise && !this.pager.reducesMotion) {
                if (!this.pager.beginTracking()) {
                    this.axis = SwipeAxis.ignored;
                    return false;
                }
                this.tracking = true;
                this.position = 0;
                this.samples = [{ time, position: 0 }];
                this.move(this.accumulatedX, time);
                this.endWhenQuiet();
                return true;
            }
            if (!this.stepped) {
                this.stepped = true;
                this.pager.stepTowards(this.accumulatedX > 0 ? AdjacentDirection.next : AdjacentDirection.previous);
            }
            return true;
        }
        if (this.tracking) {
            this.move(dx, time);
            this.endWhenQuiet();
        }
        return true;
    }

    /** Stops listening for a swipe that is under way, releasing it where it is. */
    private dispose(): void {
        this.finishTracking();
    }

    private move(dx: number, time: number): void {
        this.position += dx;
        this.samples.push({ time, position: this.position });
        this.samples = this.samples.filter((sample) => sample.time >= time - SpaceSwipe.velocityWindow);
        this.pager.track(dx);
    }

    /**
     * Without phases, a swipe ends when its input goes quiet. The quiet is how
     * the end is known, not when the fingers lifted, so the swipe releases at
     * its last input with the speed the samples before it had.
     */
    private endWhenQuiet(): void {
        clearTimeout(this.timer);
        this.timer = window.setTimeout(
            () => this.release(this.samples.at(-1)?.time ?? this.lastTime, false),
            SpaceSwipe.quiet * 1000,
        );
    }

    private finishTracking(): void {
        if (this.tracking) this.release(this.samples.at(-1)?.time ?? 0, true);
    }

    /**
     * Releases the swipe at `time` with the fingers' speed over the last 80 ms,
     * as the Mac measures it: none when they had rested longer than that.
     */
    private release(time: number, cancelled: boolean): void {
        if (!this.tracking) return;
        clearTimeout(this.timer);
        this.tracking = false;
        const first = this.samples[0];
        const last = this.samples.at(-1);
        const velocity =
            first && last && last.time > first.time && time - last.time <= SpaceSwipe.velocityWindow
                ? (last.position - first.position) / (last.time - first.time)
                : 0;
        this.pager.release(velocity, cancelled);
    }

    /** A precision touchpad's deltas: pixels, in steps a wheel's notches never take. */
    private isPrecise(event: WheelEvent): boolean {
        if (event.deltaMode !== 0) return false;
        const legacy = event as WheelEvent & { wheelDeltaX?: number; wheelDeltaY?: number };
        const notch = (value: number | undefined): boolean => value !== undefined && value !== 0 && value % 120 === 0;
        return !notch(legacy.wheelDeltaX) && !notch(legacy.wheelDeltaY);
    }

    // #endregion
}

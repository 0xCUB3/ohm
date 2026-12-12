import { ColorEditorLabel } from "@ohm/contracts";

import { ColorEditorArrow } from "./ColorEditorArrow";
import type { ColorFillDraft } from "./ColorFillDraft.svelte";

// #region Types

type KnobPointer = PointerEvent & { currentTarget: HTMLDivElement };

// #endregion

/** OhmAngleKnob's dial and pointer gestures, turning the popover's draft in place. */
export class AngleKnobModel {
    // #region Static Variables

    private static readonly radius = 16;
    private static readonly ring = AngleKnobModel.radius - 6 - 2;
    private static readonly readoutParts = ColorEditorLabel.degrees.text.split("%lld", 2);

    /** The eight ticks around the dial, in order. */
    public static readonly ticks = Array.from({ length: 8 }, (_, index) => index);
    /** The visible and accessible title of the dial. */
    public static readonly title = ColorEditorLabel.direction.text;

    // #endregion

    // #region Variables

    private readonly draft: ColorFillDraft;
    private turning: number | null;
    private lifted: boolean;
    private readonly radians: number;

    /** The angle rounded for an accessible readout. */
    public readonly wholeDegrees: number;
    /** The handle's center along the horizontal axis. */
    public readonly left: number;
    /** The handle's center along the vertical axis. */
    public readonly top: number;

    /** The readout announced for the angle. */
    public get readout(): string {
        const parts = AngleKnobModel.readoutParts;
        return `${parts[0]}${this.wholeDegrees}${parts[1]}`;
    }

    /** The angle the dial's arrow points toward. */
    public readonly degrees: number;

    /** The handle class, including the lift while it is held. */
    public get handleClass(): string {
        return `angle-knob-handle${this.lifted ? " turning" : ""}`;
    }

    // #endregion

    // #region Constructors

    /** Turns the same gradient the popover's other controls edit. */
    public constructor(draft: ColorFillDraft) {
        this.draft = draft;
        this.turning = null;
        this.lifted = $state(false);
        this.degrees = $derived(draft.fill.degrees);
        this.wholeDegrees = $derived(Math.round(this.degrees));
        this.radians = $derived((this.degrees * Math.PI) / 180);
        this.left = $derived(AngleKnobModel.radius + AngleKnobModel.ring * Math.cos(this.radians));
        this.top = $derived(AngleKnobModel.radius + AngleKnobModel.ring * Math.sin(this.radians));
    }

    // #endregion

    // #region Actions - Turning

    /** Places a tick one eighth of a turn from the previous one. */
    public tickTransform(index: number): string {
        return `rotate(${index * 45}deg) translateY(${-AngleKnobModel.radius + 4}px)`;
    }

    /** Captures the pointer and turns toward it. */
    public press(event: KnobPointer): void {
        if (event.button !== 0) return;
        event.currentTarget.setPointerCapture(event.pointerId);
        this.turning = event.pointerId;
        this.lifted = true;
        this.turnTo(event);
    }

    /** Turns the dial with its captured pointer. */
    public drag(event: KnobPointer): void {
        if (this.turning === event.pointerId) this.turnTo(event);
    }

    /** Drops the lifted handle when its captured pointer is released. */
    public release(event: PointerEvent): void {
        if (this.turning === event.pointerId) this.cancel();
    }

    /** Drops any lifted handle on cancellation. */
    public cancel(): void {
        this.turning = null;
        this.lifted = false;
    }

    /** Steps 15 degrees in the direction of an arrow key. */
    public key(event: KeyboardEvent): void {
        const arrow = ColorEditorArrow.named(event.key);
        if (!arrow) return;
        event.preventDefault();
        this.draft.turn(this.normalized(this.degrees + arrow.direction * 15));
    }

    private turnTo(event: KnobPointer): void {
        const bounds = event.currentTarget.getBoundingClientRect();
        const x = event.clientX - bounds.left - AngleKnobModel.radius;
        const y = event.clientY - bounds.top - AngleKnobModel.radius;
        if (Math.hypot(x, y) <= 4) return;
        const value = this.normalized((Math.atan2(y, x) * 180) / Math.PI);
        const eighth = Math.round(value / 45) * 45;
        this.draft.turn(this.normalized(Math.abs(value - eighth) <= 4 ? eighth : Math.round(value)));
    }

    private normalized(degrees: number): number {
        return ((degrees % 360) + 360) % 360;
    }

    // #endregion
}

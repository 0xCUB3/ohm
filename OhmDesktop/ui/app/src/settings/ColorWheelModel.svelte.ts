import { untrack } from "svelte";

import { type BrandColor, ColorEditorLabel, ColorFillStatics } from "@ohm/contracts";
import { motion as tokens, type Spring } from "@ohm/design";

import type { Timing } from "../animation/MotionTypes";
import { Timed } from "../animation/Timed";
import { ColorWheelPoint } from "../spaces/ColorWheelPoint";
import { metrics } from "./color-popover";
import { ColorEditorArrow } from "./ColorEditorArrow";
import type { ColorFillDraft } from "./ColorFillDraft.svelte";
import { ColorWheelHandleTravel, type WheelPosition } from "./ColorWheelHandleTravel";
import { ColorWheelSurface } from "./ColorWheelSurface";

// #region Types

interface WheelHandle {
    readonly id: number;
    readonly color: BrandColor;
    readonly index: number;
}

type WheelPointer = PointerEvent & { currentTarget: HTMLDivElement };

// #endregion

/** OhmColorWheel's pointer and keyboard gestures, surface size and handles for the popover's draft. */
export class ColorWheelModel {
    // #region Static Variables

    private static readonly labels = Array.from({ length: ColorFillStatics.maximumColors }, (_, index) =>
        ColorEditorLabel.colorNumber.text.replace("%lld", String(index + 1)),
    );

    // #endregion

    // #region Variables

    private readonly draft: ColorFillDraft;
    private box: HTMLDivElement | undefined;
    private width: number;
    private dragging: { pointer: number; index: number } | null;
    private lifted: boolean;
    private readonly step: number;
    private readonly selectedIndex: number;
    private readonly radius: number;
    private readonly motionReduced: boolean;
    private readonly travelSpring: Spring | null;

    /** The wheel's diameter, keeping a rim handle inside the box. */
    public readonly side: number;
    /** The wheel's center inside the box. */
    public readonly center: WheelPosition;
    /** The draft's colors keyed by their stable stop identities. */
    public readonly handles: readonly WheelHandle[];
    /** The transition used as handles enter and leave. */
    public readonly pop: Timing;

    /** The box to size and observe. */
    public get element(): HTMLDivElement | undefined {
        return this.box;
    }

    public set element(element: HTMLDivElement | undefined) {
        this.box = element;
    }

    // #endregion

    // #region Constructors

    /** Edits the same draft the popover's swatches and other controls edit. */
    public constructor(draft: ColorFillDraft) {
        this.draft = draft;
        this.box = $state<HTMLDivElement>();
        this.width = $state(296);
        this.dragging = null;
        this.lifted = $state(false);
        this.side = $derived(Math.max(Math.min(this.width, metrics.wheelHeight) - metrics.chosenHandle, 0));
        this.center = $derived({ x: this.width / 2, y: metrics.wheelHeight / 2 });
        this.radius = $derived(Math.max(this.side / 2, 1));
        this.selectedIndex = $derived(this.draft.chosenIndex);
        this.step = $derived(Math.round(ColorWheelPoint.of(this.draft.chosenColor).lightness * metrics.lightnessSteps));
        this.motionReduced = $derived(Timed.reducesMotion());
        this.travelSpring = $derived(this.draft.springs && !this.motionReduced ? tokens.colorPop : null);
        this.pop = $derived(this.motionReduced ? { duration: 0 } : tokens.colorPop);
        this.handles = $derived(
            this.draft.fill.colors.map((color, index) => ({ id: this.draft.ids[index], color, index })),
        );
        $effect(() => this.observe(this.box));
    }

    // #endregion

    // #region Actions - Drawing

    /** Paints the surface at its current size and lightness. */
    public paint(canvas: HTMLCanvasElement): void {
        ColorWheelSurface.shared.paint(canvas, this.side, this.step);
    }

    /** Keeps a mounted handle following its keyed color as it moves or springs. */
    public followHandle(element: HTMLElement, color: () => BrandColor): () => void {
        const travel = new ColorWheelHandleTravel(element);
        $effect(() => {
            const next = this.location(color());
            const timing = this.travelSpring;
            untrack(() => travel.follow(next, timing));
        });
        return () => travel.stop();
    }

    /** Whether this index is the selected handle. */
    public isChosen(index: number): boolean {
        return index === this.selectedIndex;
    }

    /** The handle's class, including its selected and held appearance. */
    public dotClass(chosen: boolean): string {
        return `color-wheel-dot${chosen ? " chosen" : ""}${chosen && this.lifted ? " held" : ""}`;
    }

    /** The numbered accessible name of a handle. */
    public label(index: number): string {
        return ColorWheelModel.labels[index] ?? ColorEditorLabel.colorNumber.text.replace("%lld", String(index + 1));
    }

    /** The handle's hue as whole degrees for its accessible value. */
    public hue(color: BrandColor): number {
        return Math.round(ColorWheelPoint.of(color).hue * 360);
    }

    private observe(element: HTMLDivElement | undefined): (() => void) | undefined {
        if (!element) return;
        const observer = new ResizeObserver(() => (this.width = element.offsetWidth));
        observer.observe(element);
        this.width = element.offsetWidth;
        return () => observer.disconnect();
    }

    private location(color: BrandColor): WheelPosition {
        const position = ColorWheelPoint.of(color).position;
        const center = this.center;
        const radius = this.radius;
        return { x: center.x + position.x * radius, y: center.y + position.y * radius };
    }

    // #endregion

    // #region Actions - Editing

    /** A handle gains selection when it receives focus. */
    public choose(index: number): void {
        this.draft.choose(index);
    }

    /** Starts moving a nearby handle, or springs the chosen handle to a press on the disc. */
    public press(event: WheelPointer): void {
        if (event.button !== 0) return;
        event.currentTarget.setPointerCapture(event.pointerId);
        const bounds = event.currentTarget.getBoundingClientRect();
        const pressed = { x: event.clientX - bounds.left, y: event.clientY - bounds.top };
        let near: number | null = null;
        let nearest = Infinity;
        this.draft.fill.colors.forEach((color, index) => {
            const handle = this.location(color);
            const distance = Math.hypot(handle.x - pressed.x, handle.y - pressed.y);
            if (distance < metrics.reach && distance < nearest) {
                near = index;
                nearest = distance;
            }
        });
        const index = near ?? this.draft.chosenIndex;
        if (near !== null) this.choose(near);
        this.dragging = { pointer: event.pointerId, index };
        this.lifted = true;
        this.move(event, index, near === null);
    }

    /** Moves the held handle directly with its captured pointer. */
    public drag(event: WheelPointer): void {
        const press = this.dragging;
        if (!press || event.pointerId !== press.pointer) return;
        this.move(event, press.index, false);
    }

    /** Drops the handle when its pointer stops dragging. */
    public release(event: PointerEvent): void {
        if (this.dragging?.pointer !== event.pointerId) return;
        this.dragging = null;
        this.lifted = false;
    }

    /** Turns the focused handle by one hue step in the arrow's direction. */
    public key(index: number, event: KeyboardEvent): void {
        const arrow = ColorEditorArrow.named(event.key);
        if (!arrow) return;
        event.preventDefault();
        const point = ColorWheelPoint.of(this.draft.fill.colors[index]);
        const by = arrow.direction * metrics.turnStep;
        this.choose(index);
        this.draft.move(new ColorWheelPoint(point.hue + by + 1, point.vibrancy, point.lightness).color, index, false);
    }

    private move(event: WheelPointer, index: number, springs: boolean): void {
        const lightness = ColorWheelPoint.of(this.draft.fill.colors[index]).lightness;
        const bounds = event.currentTarget.getBoundingClientRect();
        const center = this.center;
        const radius = this.radius;
        const color = ColorWheelPoint.at(
            {
                x: (event.clientX - bounds.left - center.x) / radius,
                y: (event.clientY - bounds.top - center.y) / radius,
            },
            lightness,
        ).color;
        this.draft.move(color, index, springs);
    }

    // #endregion
}

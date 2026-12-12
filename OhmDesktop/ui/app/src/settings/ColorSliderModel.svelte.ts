import { BrandColorStyle } from "../appearance/BrandColorStyle";
import { metrics } from "./color-popover";
import { ColorEditorArrow } from "./ColorEditorArrow";
import type { ColorSliderValue } from "./ColorSliderValue";

// #region Types

type SliderPointer = PointerEvent & { currentTarget: HTMLDivElement };

// #endregion

/** OhmColorSlider's track geometry and input gestures, sharing value ownership with the edited well or draft. */
export class ColorSliderModel {
    // #region Static Variables

    private static readonly inset = metrics.sliderThumb / 2;

    // #endregion

    // #region Variables

    private readonly input: ColorSliderValue;
    private box: HTMLDivElement | undefined;
    private dragging: number | null;
    private lifted: boolean;
    private readonly span: number;

    /** The measured track width, also used by its grain overlay. */
    public width: number;
    /** The gradient CSS derived from the track's supplied colors. */
    public readonly gradient: string;
    /** The thumb's center along the track, in CSS pixels. */
    public readonly thumbLeft: number;
    /** The thumb's displayed color. */
    public readonly thumbColor: string;
    /** The value announced as a whole percentage. */
    public readonly percent: number;

    /** The observed track. */
    public get element(): HTMLDivElement | undefined {
        return this.box;
    }

    public set element(element: HTMLDivElement | undefined) {
        this.box = element;
    }

    /** The thumb's class, including the lift while it is held. */
    public get thumbClass(): string {
        return `color-slider-thumb${this.lifted ? " held" : ""}`;
    }

    // #endregion

    // #region Constructors

    /** Measures its own track and edits the supplied slider value. */
    public constructor(input: ColorSliderValue) {
        this.input = input;
        this.box = $state<HTMLDivElement>();
        this.width = $state(296);
        this.dragging = null;
        this.lifted = $state(false);
        this.span = $derived(Math.max(this.width - 2 * ColorSliderModel.inset, 1));
        this.gradient = $derived(
            `linear-gradient(to right, ${input.track.map((color) => BrandColorStyle.css(color)).join(", ")})`,
        );
        this.thumbLeft = $derived(ColorSliderModel.inset + this.clamp(input.value) * this.span);
        this.thumbColor = $derived(BrandColorStyle.css(input.thumb));
        this.percent = $derived(Math.round(input.value * 100));
        $effect(() => this.observe(this.box));
    }

    // #endregion

    // #region Actions - Editing

    /** Takes the pressed position and captures the pointer for the drag. */
    public press(event: SliderPointer): void {
        if (event.button !== 0) return;
        event.currentTarget.setPointerCapture(event.pointerId);
        this.dragging = event.pointerId;
        this.lifted = true;
        this.move(event);
    }

    /** Sends the captured pointer's position to the value. */
    public drag(event: SliderPointer): void {
        if (this.dragging === event.pointerId) this.move(event);
    }

    /** Drops the thumb when its captured pointer is released. */
    public release(event: PointerEvent): void {
        if (this.dragging === event.pointerId) this.cancel();
    }

    /** Drops any pressed thumb on cancellation. */
    public cancel(): void {
        this.dragging = null;
        this.lifted = false;
    }

    /** Moves the value five percentage points in the arrow's direction. */
    public key(event: KeyboardEvent): void {
        const arrow = ColorEditorArrow.named(event.key);
        if (!arrow) return;
        event.preventDefault();
        this.input.change(this.clamp(this.input.value + arrow.direction * 0.05));
    }

    private move(event: SliderPointer): void {
        const bounds = event.currentTarget.getBoundingClientRect();
        this.input.change(this.clamp((event.clientX - bounds.left - ColorSliderModel.inset) / this.span));
    }

    private clamp(value: number): number {
        return Math.min(Math.max(value, 0), 1);
    }

    private observe(element: HTMLDivElement | undefined): (() => void) | undefined {
        if (!element) return;
        const observer = new ResizeObserver(() => (this.width = element.offsetWidth));
        observer.observe(element);
        this.width = element.offsetWidth;
        return () => observer.disconnect();
    }

    // #endregion
}

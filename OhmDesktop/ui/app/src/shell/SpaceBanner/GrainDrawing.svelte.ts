import { untrack } from "svelte";

import { GrainTexture } from "./GrainTexture";

// #region Types

/** The area the banner gives its texture, in CSS pixels. */
export interface GrainSize {
    readonly width: number;
    readonly height: number;
}

// #endregion

/** Paints the banner's seeded texture, matching BrowserSpaceThemeTexture. */
export class GrainDrawing {
    // #region Variables

    /** The canvas the banner supplies for the texture. */
    public canvas: HTMLCanvasElement | undefined;

    // #endregion

    // #region Constructors

    /** Redraws when the banner's dimensions change. */
    public constructor(input: { readonly current: GrainSize }) {
        $effect(() => {
            const width = input.current.width;
            const height = input.current.height;
            untrack(() => this.draw(width, height));
        });
    }

    // #endregion

    // #region Actions - Drawing

    private draw(width: number, height: number): void {
        const canvas = this.canvas;
        const context = canvas?.getContext("2d");
        if (!canvas || !context) return;
        const scale = window.devicePixelRatio || 1;
        canvas.width = Math.round(width * scale);
        canvas.height = Math.round(height * scale);
        context.setTransform(scale, 0, 0, scale, 0, 0);
        context.clearRect(0, 0, width, height);
        const count = Math.min(GrainTexture.samples.length, Math.max(800, Math.floor((width * height) / 24)));
        this.paint(context, width, height, count, 0, "rgb(255 255 255 / 0.46)");
        this.paint(context, width, height, count, 1, "rgb(0 0 0 / 0.38)");
    }

    private paint(
        context: CanvasRenderingContext2D,
        width: number,
        height: number,
        count: number,
        first: number,
        fill: string,
    ): void {
        context.fillStyle = fill;
        context.beginPath();
        for (let index = first; index < count; index += 2) {
            const [x, y, diameter] = GrainTexture.samples[index];
            const radius = diameter / 2;
            context.moveTo(x * width + diameter, y * height + radius);
            context.arc(x * width + radius, y * height + radius, radius, 0, Math.PI * 2);
        }
        context.fill();
    }

    // #endregion
}

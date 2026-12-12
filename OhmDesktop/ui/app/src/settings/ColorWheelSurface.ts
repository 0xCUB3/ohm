import { ColorWheelPoint } from "../spaces/ColorWheelPoint";
import { metrics } from "./color-popover";

/** The color wheel raster and dot overlay, as OhmColorWheelImage and OhmColorWheelSurface draw them. */
export class ColorWheelSurface {
    // #region Static Variables

    /** The shared wheel, keeping each lightness step's raster for later popovers. */
    public static readonly shared = new ColorWheelSurface();

    // #endregion

    // #region Variables

    private readonly images: Map<number, HTMLCanvasElement>;
    private coordinates: Float64Array | null;

    // #endregion

    // #region Constructors

    private constructor() {
        this.images = new Map();
        this.coordinates = null;
    }

    // #endregion

    // #region Actions - Drawing

    /** Draws the wheel at the chosen lightness beneath its dot grid. */
    public paint(element: HTMLCanvasElement, side: number, step: number): void {
        const context = element.getContext("2d");
        if (!context || side <= 0) return;
        const scale = window.devicePixelRatio || 1;
        element.width = Math.round(side * scale);
        element.height = Math.round(side * scale);
        context.setTransform(scale, 0, 0, scale, 0, 0);
        context.clearRect(0, 0, side, side);
        context.imageSmoothingEnabled = true;
        context.imageSmoothingQuality = "high";
        context.drawImage(this.image(step), 0, 0, side, side);
        context.save();
        context.beginPath();
        context.arc(side / 2, side / 2, side / 2, 0, Math.PI * 2);
        context.clip();
        context.fillStyle = "rgb(255 255 255 / 0.3)";
        context.beginPath();
        for (let x = metrics.gridSpacing / 2; x < side; x += metrics.gridSpacing) {
            for (let y = metrics.gridSpacing / 2; y < side; y += metrics.gridSpacing) {
                context.moveTo(x + 0.6, y);
                context.arc(x, y, 0.6, 0, Math.PI * 2);
            }
        }
        context.fill();
        context.restore();
    }

    private image(step: number): HTMLCanvasElement {
        const cached = this.images.get(step);
        if (cached) return cached;
        const size = metrics.imageSize;
        const lightness = step / metrics.lightnessSteps;
        const image = document.createElement("canvas");
        image.width = size;
        image.height = size;
        const context = image.getContext("2d");
        if (!context) throw new Error("The color wheel raster requires a 2D canvas context.");
        const pixels = context.createImageData(size, size);
        const coordinates = this.coordinates;
        if (coordinates) this.draw(pixels.data, coordinates, lightness);
        else this.drawFirst(pixels.data, size, lightness);
        context.putImageData(pixels, 0, 0);
        this.images.set(step, image);
        return image;
    }

    /** The first raster also keeps each pixel's wheel coordinates and coverage for later lightness steps. */
    private drawFirst(data: Uint8ClampedArray, size: number, lightness: number): void {
        const half = size / 2;
        const coordinates = new Float64Array(size * size * 3);
        for (let row = 0; row < size; row++) {
            for (let column = 0; column < size; column++) {
                const x = (column + 0.5 - half) / half;
                const y = (row + 0.5 - half) / half;
                const coverage = Math.min(Math.max((1 - Math.hypot(x, y)) * half + 0.5, 0), 1);
                if (coverage <= 0) continue;
                const pixel = row * size + column;
                const point = ColorWheelPoint.at({ x, y }, lightness);
                coordinates[pixel * 3] = point.hue;
                coordinates[pixel * 3 + 1] = point.vibrancy;
                coordinates[pixel * 3 + 2] = coverage;
                this.write(data, pixel * 4, point, coverage);
            }
        }
        this.coordinates = coordinates;
    }

    private draw(data: Uint8ClampedArray, coordinates: Float64Array, lightness: number): void {
        for (let pixel = 0, site = 0; pixel < data.length; pixel += 4, site += 3) {
            const coverage = coordinates[site + 2];
            if (coverage <= 0) continue;
            const point = new ColorWheelPoint(coordinates[site], coordinates[site + 1], lightness);
            this.write(data, pixel, point, coverage);
        }
    }

    private write(data: Uint8ClampedArray, offset: number, point: ColorWheelPoint, coverage: number): void {
        const color = point.color;
        data[offset] = Math.round(color.red * 255);
        data[offset + 1] = Math.round(color.green * 255);
        data[offset + 2] = Math.round(color.blue * 255);
        data[offset + 3] = Math.round(coverage * 255);
    }

    // #endregion
}

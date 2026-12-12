/** Frames the exported page as the Mac's BrowserPage.portraitImage does. */
export class PortraitCapture {
    // #region Static Variables

    /** The frame's insets and page corner in points. */
    private static readonly horizontalInset = 64;
    private static readonly verticalInset = 72;
    private static readonly pageRadius = 12;
    private static readonly shadowRadius = 30;
    private static readonly shadowOffset = 14;
    private static readonly gradientAngle = (35 * Math.PI) / 180;

    // #endregion

    // #region Actions - Framing

    public static async frame(png: Uint8Array, width: number): Promise<Uint8Array> {
        const page = await createImageBitmap(new Blob([Uint8Array.from(png)], { type: "image/png" }));
        try {
            const scale = page.width / width;
            const insetX = PortraitCapture.horizontalInset * scale;
            const insetY = PortraitCapture.verticalInset * scale;
            const canvas = new OffscreenCanvas(
                Math.round(page.width + 2 * insetX),
                Math.round(page.height + 2 * insetY),
            );
            const context = canvas.getContext("2d");
            if (!context) throw new Error("The portrait canvas is unavailable.");

            this.drawBackdrop(context, canvas.width, canvas.height);
            this.drawPage(context, page, scale, insetX, insetY);
            const image = await canvas.convertToBlob({ type: "image/png" });
            return new Uint8Array(await image.arrayBuffer());
        } finally {
            page.close();
        }
    }

    private static drawBackdrop(context: OffscreenCanvasRenderingContext2D, width: number, height: number): void {
        const x = Math.cos(PortraitCapture.gradientAngle);
        const y = Math.sin(PortraitCapture.gradientAngle);
        const extent = (width * x + height * y) / 2;
        const gradient = context.createLinearGradient(
            width / 2 - x * extent,
            height / 2 - y * extent,
            width / 2 + x * extent,
            height / 2 + y * extent,
        );
        gradient.addColorStop(0, "rgb(40.8 51 86.7)");
        gradient.addColorStop(0.5, "rgb(122.4 63.75 132.6)");
        gradient.addColorStop(1, "rgb(35.7 137.7 158.1)");
        context.fillStyle = gradient;
        context.fillRect(0, 0, width, height);
    }

    private static drawPage(
        context: OffscreenCanvasRenderingContext2D,
        page: ImageBitmap,
        scale: number,
        x: number,
        y: number,
    ): void {
        const shadowInset = 2 * scale;
        const radius = PortraitCapture.pageRadius * scale;
        context.save();
        context.shadowColor = "rgb(0 0 0 / 38%)";
        context.shadowBlur = PortraitCapture.shadowRadius * scale;
        context.shadowOffsetY = PortraitCapture.shadowOffset * scale;
        context.fillStyle = "rgb(0 0 0 / 18%)";
        context.beginPath();
        context.roundRect(
            x - shadowInset,
            y - shadowInset,
            page.width + 2 * shadowInset,
            page.height + 2 * shadowInset,
            radius + shadowInset,
        );
        context.fill();
        context.restore();

        context.beginPath();
        context.roundRect(x, y, page.width, page.height, radius);
        context.clip();
        context.drawImage(page, x, y);
    }

    // #endregion
}

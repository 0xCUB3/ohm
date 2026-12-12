import { CapturePage, EnginePresentationResponder, type PageArea, type PageCaptured } from "@ohm/contracts";
import type { OhmKernel } from "@ohm/core-client";

// #region Types

interface WaitingCapture {
    readonly pageId: string;
    readonly settle: (png: Uint8Array | null) => void;
}

// #endregion

/** Correlates an explicit region capture with its engine's native-scale PNG. */
export class DeveloperCaptures extends EnginePresentationResponder {
    // #region Static Variables

    public static readonly shared = new DeveloperCaptures();
    private static readonly waitLimit = 5000;

    // #endregion

    // #region Variables

    private readonly waiting = new Map<string, WaitingCapture>();

    // #endregion

    // #region Actions - Capture

    /** Takes the area in surface coordinates, with an output width of zero for native pixels. */
    public capture(core: OhmKernel, pageId: string, area: PageArea): Promise<Uint8Array> {
        const captureId = crypto.randomUUID();
        return new Promise((resolve, reject) => {
            const settle = (png: Uint8Array | null): void => {
                this.waiting.delete(captureId);
                clearTimeout(timer);
                if (png) resolve(png);
                else reject(new Error("The page supplied no image."));
            };
            const timer = setTimeout(() => settle(null), DeveloperCaptures.waitLimit);
            this.waiting.set(captureId, { pageId, settle });
            void core.request(CapturePage({ pageId, captureId, area, width: 0 })).then(
                (accepted) => {
                    if (!accepted) settle(null);
                },
                () => settle(null),
            );
        });
    }

    public override pageCaptured(report: PageCaptured): void {
        const waiting = this.waiting.get(report.captureId);
        if (waiting?.pageId === report.pageId) waiting.settle(report.png);
    }

    // #endregion
}

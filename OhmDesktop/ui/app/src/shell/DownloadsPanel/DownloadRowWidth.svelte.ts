import { DownloadRowPresentationStatics } from "@ohm/contracts";

/**
 * Whether a download row is wide enough to keep its transfer details on one
 * line, measured as it is drawn, against the core's
 * `DownloadRowPresentation.InlineMinimumWidth`, as the Mac's
 * `BrowserDownloadRowLabel` measures its own width.
 */
export class DownloadRowWidth {
    // #region Variables

    private wide = $state(false);

    /** Whether the row is at least the inline layout's minimum width. */
    public get isWide(): boolean {
        return this.wide;
    }

    // #endregion

    // #region Actions - Measuring

    /** Measures `element` as long as it is on screen. */
    public observe(element: HTMLElement): () => void {
        const observer = new ResizeObserver(() => {
            this.wide = element.clientWidth >= DownloadRowPresentationStatics.inlineMinimumWidth;
        });
        observer.observe(element);
        return () => observer.disconnect();
    }

    // #endregion
}

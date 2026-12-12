/** Holds embedded pages in live resizing until all of the window's gestures release them. */
export class PageResizeHold {
    // #region Static Variables

    private static count = 0;
    private static pendingRelease: number | null = null;

    // #endregion

    // #region Actions - Resizing

    /** Marks the page surfaces so their contents can update after their frame changes. */
    public static take(): () => void {
        if (PageResizeHold.pendingRelease !== null) {
            cancelAnimationFrame(PageResizeHold.pendingRelease);
            PageResizeHold.pendingRelease = null;
        }
        if (PageResizeHold.count++ === 0) PageResizeHold.mark(true);
        let held = true;
        return () => {
            if (!held) return;
            held = false;
            if (--PageResizeHold.count !== 0) return;
            // Keep the final geometry in the drag until the browser has laid it out.
            PageResizeHold.pendingRelease = requestAnimationFrame(() => {
                PageResizeHold.pendingRelease = requestAnimationFrame(() => {
                    PageResizeHold.pendingRelease = null;
                    PageResizeHold.mark(false);
                });
            });
        };
    }

    private static mark(live: boolean): void {
        document.documentElement.toggleAttribute("data-live-resize", live);
    }

    // #endregion
}

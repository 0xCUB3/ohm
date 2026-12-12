/**
 * The appearance editor's stage, as the Mac's BrowserOhmForgeStage lays it
 * out: its sidebar field fills the stage's whole box, its padding included,
 * so the field is drawn at the box's size, followed as it changes.
 */
export class StageModel {
    // #region Variables

    private measured = $state.raw({ width: 720, height: 284 });

    /** The stage's box, in pixels. */
    public get size(): { readonly width: number; readonly height: number } {
        return this.measured;
    }

    // #endregion

    // #region Actions - Layout

    /** Follows the stage `element`'s box, until the returned function stops it. */
    public measure(element: HTMLElement): () => void {
        const observer = new ResizeObserver(() => this.take(element));
        observer.observe(element);
        return () => observer.disconnect();
    }

    private take(element: HTMLElement): void {
        const { offsetWidth: width, offsetHeight: height } = element;
        if (width !== this.measured.width || height !== this.measured.height) this.measured = { width, height };
    }

    // #endregion
}

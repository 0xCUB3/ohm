/**
 * Measures whether a row fits inside its container for `Fits.svelte`, as
 * SwiftUI's `ViewThatFits` switches between a row and a stack as width or
 * fonts change.
 */
export class FitsLayout {
    // #region Variables

    private room: HTMLElement | null = null;
    private probe: HTMLElement | null = null;
    private observer: ResizeObserver | null = null;

    /** Whether the wide row currently fits inside its container. */
    public fits = $state(true);

    // #endregion

    // #region Actions - Observing

    /** Attaches the container element whose width bounds the row. */
    public attachRoom(element: HTMLElement): () => void {
        this.room = element;
        this.reconnect();
        return () => {
            if (this.room === element) this.room = null;
            this.reconnect();
        };
    }

    /** Attaches the off-flow probe copy of the row whose natural width is measured. */
    public attachProbe(element: HTMLElement): () => void {
        this.probe = element;
        this.reconnect();
        return () => {
            if (this.probe === element) this.probe = null;
            this.reconnect();
        };
    }

    private reconnect(): void {
        this.observer?.disconnect();
        this.observer = null;
        if (!this.room || !this.probe) return;
        this.check();
        this.observer = new ResizeObserver(() => this.check());
        this.observer.observe(this.room);
        this.observer.observe(this.probe);
    }

    private check(): void {
        if (!this.room || !this.probe) return;
        this.fits = this.probe.scrollWidth <= this.room.clientWidth + 0.5;
    }

    // #endregion
}

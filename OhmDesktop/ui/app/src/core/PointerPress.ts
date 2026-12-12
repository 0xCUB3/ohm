/** A primary pointer gesture that began and ended over the same control. */
export class PointerPress {
    // #region Variables

    /** The document listeners that live only until this gesture ends. */
    private tracking: AbortController | null = null;
    /** The original control, available only to the release event that ended the gesture. */
    private readonly releases = new WeakMap<PointerEvent, Element>();

    // #endregion

    // #region Actions - Pressing

    /** Records a primary press and follows its end even when it leaves the control. */
    public begin(event: PointerEvent): void {
        if (!event.isTrusted || !event.isPrimary || event.button !== 0 || !(event.currentTarget instanceof Element))
            return;
        this.cancel();
        const target = event.currentTarget;
        // Page content may live in another frame. Keep the release in the
        // shell, and still require the real hit to be on the control.
        target.setPointerCapture(event.pointerId);
        const document = target.ownerDocument;
        const tracking = new AbortController();
        this.tracking = tracking;
        tracking.signal.addEventListener("abort", () => {
            if (target.hasPointerCapture(event.pointerId)) target.releasePointerCapture(event.pointerId);
        });
        const options = { capture: true, signal: tracking.signal };
        document.addEventListener(
            "pointerdown",
            (press) => {
                if (press.isPrimary && press.button === 0) this.cancel();
            },
            options,
        );
        document.addEventListener(
            "pointerup",
            (release) => {
                if (release.pointerId === event.pointerId) this.release(release, target);
            },
            options,
        );
        document.addEventListener(
            "pointercancel",
            (cancellation) => {
                if (cancellation.pointerId === event.pointerId) this.cancel();
            },
            options,
        );
        document.defaultView?.addEventListener("blur", () => this.cancel(), { signal: tracking.signal });
    }

    /** Ends tracking and leaves an eligible release available during its dispatch. */
    private release(event: PointerEvent, target: Element): void {
        this.cancel();
        if (event.button !== 0 || !target.contains(target.ownerDocument.elementFromPoint(event.clientX, event.clientY)))
            return;
        this.releases.set(event, target);
    }

    /** Takes the gesture once, provided the release belongs to the original control. */
    public end(event: PointerEvent): boolean {
        const target = this.releases.get(event);
        this.releases.delete(event);
        return target === event.currentTarget;
    }

    /** Drops a gesture that was canceled. */
    public cancel(): void {
        this.tracking?.abort();
        this.tracking = null;
    }

    // #endregion
}

/**
 * The newest value of a drag, handed on at most once an animation frame and
 * never while the last one is still on its way to the core: a value that comes
 * while one is out waits, and a newer one takes its place, so a slow core
 * never builds a queue, values in between are dropped, and the last one always
 * arrives. The Mac's color popover keeps the same pace for its well.
 */
export class PacedSend<T> {
    // #region Variables

    private readonly deliver: (value: T) => Promise<unknown>;
    private waiting: { readonly value: T } | null = null;
    private frame: number | null = null;
    private sending = false;
    private idle = $state(true);

    /** Whether nothing waits and nothing is on its way, so what the core shows is the last value handed on. */
    public get isSettled(): boolean {
        return this.idle;
    }

    // #endregion

    // #region Constructors

    /** Hands each value on with `deliver`, whose promise settles once the core has taken it. */
    public constructor(deliver: (value: T) => Promise<unknown>) {
        this.deliver = deliver;
    }

    // #endregion

    // #region Actions - Sending

    /** Takes `value` as the newest, handed on at the next frame unless one is on its way. */
    public push(value: T): void {
        this.waiting = { value };
        this.idle = false;
        if (this.frame === null && !this.sending) this.frame = requestAnimationFrame(() => this.send());
    }

    /** Hands on what waits now, as a drag ends, unless one is on its way, after which it follows. */
    public flush(): void {
        if (this.frame === null) return;
        cancelAnimationFrame(this.frame);
        this.send();
    }

    private send(): void {
        this.frame = null;
        const waiting = this.waiting;
        if (!waiting) {
            this.idle = !this.sending;
            return;
        }
        this.waiting = null;
        this.sending = true;
        void this.deliver(waiting.value)
            .catch(() => undefined)
            .finally(() => this.delivered());
    }

    private delivered(): void {
        this.sending = false;
        if (this.waiting) {
            this.frame ??= requestAnimationFrame(() => this.send());
            return;
        }
        this.idle = this.frame === null;
    }

    // #endregion
}

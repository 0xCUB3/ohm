/**
 * One page the development engine holds: a frame a page card shows, the
 * address it loads and the zoom it shows at, which the card follows, and the
 * icon its site gave. Each load
 * is counted, so a load that a newer one or the page's closing superseded
 * reports nothing further, as an engine's navigations do.
 */
export class DevPage {
    // #region Variables

    /** The page's identity, as the core named it. */
    public readonly id: string;

    /** What a page card draws, which it follows as it changes. */
    private address = $state<string | null>(null);
    private factor = $state(1);
    private image: Uint8Array | null = null;
    private loads = 0;
    private closed = false;

    /** The address the frame shows, or null before the page's first load. */
    public get url(): string | null {
        return this.address;
    }

    /** The factor the page shows at, as `ZoomPage` last set it. */
    public get zoom(): number {
        return this.factor;
    }

    /** The zoom a page card draws the page's frame at, or null at its own size. */
    public get frameZoom(): number | null {
        return this.factor === 1 ? null : this.factor;
    }

    /** The PNG of the icon the page's site gave for the document it shows, or null while it has none. */
    public get icon(): Uint8Array | null {
        return this.image;
    }

    // #endregion

    // #region Constructors

    public constructor(id: string) {
        this.id = id;
    }

    // #endregion

    // #region Actions - Loading

    /** Starts loading `url` in place of what the page showed, and answers the load's number. */
    public load(url: string): number {
        this.loads += 1;
        this.address = url;
        this.image = null;
        return this.loads;
    }

    /** Whether load `load` is still the page's latest, on a page that has not closed. */
    public isCurrent(load: number): boolean {
        return !this.closed && load === this.loads;
    }

    /** The page went: none of its loads reports again. */
    public close(): void {
        this.closed = true;
    }

    // #endregion

    // #region Mutators

    /** Keeps the icon load `load` found, unless a later load or the page's closing superseded it. */
    public keepIcon(load: number, image: Uint8Array): boolean {
        if (!this.isCurrent(load)) return false;
        this.image = image;
        return true;
    }

    /** Shows the page at `factor` times its size. */
    public setZoom(factor: number): void {
        this.factor = factor;
    }

    // #endregion
}

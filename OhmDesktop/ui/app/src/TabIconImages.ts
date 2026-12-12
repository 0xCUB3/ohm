// #region Types

/** An image a tab's page drew, as an object URL, with the page and icon address it was drawn for. */
export interface DrawnTabIcon {
    readonly key: string;
    readonly url: string;
}

// #endregion

/**
 * The images the window's tabs wear: the icon a page's engine last drew for
 * each tab, as an object URL, so a tab keeps its icon after its page unloads
 * for as long as the window runs (the icon store keeps it across launches),
 * and the marks bundled for tabs whose pages never load. Each window is its
 * own document, so the document keeps one.
 */
export class TabIconImages {
    // #region Static Variables

    /** The document's images. */
    public static readonly shared = new TabIconImages();

    // #endregion

    // #region Variables

    private readonly drawn: Map<string, DrawnTabIcon>;

    /**
     * Icons bundled for tabs whose pages never load, by tab: the Getting
     * Started practice's tabs wear the marks shipped for them, as a loaded
     * page would leave them, where the Mac's practice sets each tab's favicon.
     */
    public readonly bundled: Map<string, string>;

    // #endregion

    // #region Constructors

    private constructor() {
        this.drawn = new Map();
        this.bundled = new Map();
    }

    // #endregion

    // #region Actions - Reading

    /** The icon the window last drew for `tabId`, or null, without asking its page again. */
    public static cached(tabId: string): string | null {
        const images = TabIconImages.shared;
        return images.bundled.get(tabId) ?? images.drawn.get(tabId)?.url ?? null;
    }

    /** The image the window last drew for `tabId`, if it drew one. */
    public drawnFor(tabId: string): DrawnTabIcon | undefined {
        return this.drawn.get(tabId);
    }

    // #endregion

    // #region Actions - Drawing

    /**
     * Wears `image` for `tabId`, drawn for `key`, answering its object URL. An
     * image another view of the same tab, such as a split's icon stack, may
     * still show stays valid; a tab's few images live as long as the window.
     */
    public adopt(tabId: string, key: string, image: Uint8Array): string {
        const url = URL.createObjectURL(new Blob([image as Uint8Array<ArrayBuffer>], { type: "image/png" }));
        this.drawn.set(tabId, { key, url });
        return url;
    }

    // #endregion
}

/**
 * The icon a site gives a page the development engine shows, found where an
 * engine looks when a document names none: the site's `/favicon.ico`. The
 * engine reads it across origins only as far as the site allows, and keeps it
 * as a PNG, as Chromium's side keeps the image it hands the interface for
 * `PageIcon`. A site that does not let it read the icon gives none, and the
 * tab keeps the icon it shows without one.
 */
export class SiteIcon {
    // #region Static Variables

    /** The schemes whose sites keep an icon at their root. */
    private static readonly schemes: readonly string[] = ["http:", "https:"];

    /** The size an icon with no size of its own, such as an SVG with only a view box, is drawn at. */
    private static readonly defaultSize = 32;

    /** The largest an icon is kept at, past what a tab or a pinned tile draws. */
    private static readonly largestSize = 64;

    /** The type the engine keeps an icon as. */
    private static readonly keptType = "image/png";

    // #endregion

    // #region Variables

    private readonly source: URL | null;

    // #endregion

    // #region Constructors

    /** The icon of the site that shows `pageUrl`. */
    public constructor(pageUrl: string) {
        const page = URL.canParse(pageUrl) ? new URL(pageUrl) : null;
        this.source = page && SiteIcon.schemes.includes(page.protocol) ? new URL("/favicon.ico", page.origin) : null;
    }

    // #endregion

    // #region Actions - Reading

    /** The site's icon as a PNG, or null when it has none the engine may read. */
    public async read(): Promise<Uint8Array | null> {
        if (!this.source) return null;
        try {
            const response = await fetch(this.source, { mode: "cors", credentials: "omit", cache: "no-store" });
            if (!response.ok) return null;
            const image = await response.blob();
            return image.type.startsWith("image/") ? await this.encoded(image) : null;
        } catch {
            return null;
        }
    }

    /** `image` drawn at its own size, within the largest kept, and encoded as a PNG; null when it does not decode. */
    private async encoded(image: Blob): Promise<Uint8Array | null> {
        const address = URL.createObjectURL(image);
        try {
            const decoded = new Image();
            decoded.src = address;
            await decoded.decode();
            const canvas = document.createElement("canvas");
            canvas.width = Math.min(decoded.naturalWidth || SiteIcon.defaultSize, SiteIcon.largestSize);
            canvas.height = Math.min(decoded.naturalHeight || SiteIcon.defaultSize, SiteIcon.largestSize);
            const context = canvas.getContext("2d");
            if (!context) return null;
            context.drawImage(decoded, 0, 0, canvas.width, canvas.height);
            const png = await new Promise<Blob | null>((resolve) => canvas.toBlob(resolve, SiteIcon.keptType));
            return png ? new Uint8Array(await png.arrayBuffer()) : null;
        } catch {
            return null;
        } finally {
            URL.revokeObjectURL(address);
        }
    }

    // #endregion
}

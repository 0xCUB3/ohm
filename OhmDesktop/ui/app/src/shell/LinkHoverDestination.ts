/**
 * Safe, text-only destination for a hovered link, matching the Mac's
 * `BrowserLinkHoverDestination`: keeps URL escapes intact so directional
 * controls or encoded delimiters never change visual meaning, strips
 * credentials, and rejects addresses over 8,192 UTF-8 bytes or without a
 * scheme.
 */
export class LinkHoverDestination {
    // #region Static Variables

    private static readonly maxUtf8Bytes = 8_192;

    /** How much of the end stays in view when one line truncates the middle. */
    private static readonly tailLength = 16;

    private static readonly encoder = new TextEncoder();

    // #endregion

    // #region Variables

    /** The formatted address shown in the preview, never opened directly. */
    public readonly text: string;

    /** What a single line shows before the ellipsis, truncated only when the line runs out of room. */
    public get head(): string {
        return this.text.slice(0, -LinkHoverDestination.tailLength);
    }

    /** The end a single line always keeps in view after the ellipsis. */
    public get tail(): string {
        return this.text.slice(-LinkHoverDestination.tailLength);
    }

    // #endregion

    // #region Constructors

    private constructor(text: string) {
        this.text = text;
    }

    // #endregion

    // #region Actions - Parsing

    /** Formats `resolvedUrl` as a hover destination, or null when missing, oversized, or invalid. */
    public static parse(resolvedUrl: string | null | undefined): LinkHoverDestination | null {
        if (!resolvedUrl) return null;
        if (LinkHoverDestination.encoder.encode(resolvedUrl).length > LinkHoverDestination.maxUtf8Bytes) return null;
        let parsed: URL;
        try {
            parsed = new URL(resolvedUrl);
        } catch {
            return null;
        }
        if (!parsed.protocol) return null;
        parsed.username = "";
        parsed.password = "";
        return new LinkHoverDestination(parsed.href);
    }

    // #endregion
}

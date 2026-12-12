import { OhmMonogramStyle, type OhmMonogramStyleVisitor, visitOhmMonogramStyle } from "@ohm/contracts";

/**
 * Resolves each core `OhmMonogramStyle` to its Windows CSS font stack through
 * the generated visitor, matching the Mac's `.serif` and `.default` designs in
 * `BrowserSpaceOhmChargeGlyph`.
 */
export class OhmMonogramFont implements OhmMonogramStyleVisitor<string> {
    // #region Static Variables

    /** The shared monogram typeface visitor. */
    public static readonly shared = new OhmMonogramFont();

    // #endregion

    // #region Actions - Typefaces

    /** The CSS font-family for `style`, defaulting to serif when omitted. */
    public of(style: OhmMonogramStyle | null | undefined): string {
        return visitOhmMonogramStyle(style ?? OhmMonogramStyle.serif, this);
    }

    public serif(): string {
        return "Georgia, 'Times New Roman', serif";
    }

    public sans(): string {
        return "'Segoe UI Variable Text', 'Segoe UI', sans-serif";
    }

    // #endregion
}

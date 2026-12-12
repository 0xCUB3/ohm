/**
 * Why a page's export or print made nothing, with what the person reads, as
 * the Mac's `BrowserPageExportError` describes it.
 */
export class PageExportError extends Error {
    // #region Static Variables

    /** The page had no document to export, as `BrowserPageExportError.pageUnavailable` says. */
    public static readonly pageUnavailable = "There is no loaded page to export.";

    // #endregion

    // #region Constructors

    public constructor(message: string) {
        super(message);
        this.name = "PageExportError";
    }

    // #endregion
}

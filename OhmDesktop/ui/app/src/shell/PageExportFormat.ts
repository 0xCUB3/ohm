import { PageExportFormat as EngineExportFormat, type PageLiveState } from "@ohm/contracts";

/**
 * A kind of file a page is saved as, as the Mac's PDF export and its
 * `BrowserPageArchiveFormat` declare one: what the engine exports, the
 * file's extension, what the Save As dialog calls it, and the notice a
 * failed save begins with (`BrowserPage.exportPDF`, `exportWebArchive`).
 * Ohm's Chromium keeps a page's archive as MHTML.
 */
export class PageExportFormat {
    // #region Static Variables

    public static readonly pdf = new PageExportFormat(
        EngineExportFormat.Pdf,
        "pdf",
        "PDF Document",
        "The page couldn’t be exported.",
    );

    public static readonly webArchive = new PageExportFormat(
        EngineExportFormat.Mhtml,
        "mhtml",
        "Web Archive",
        "The page couldn’t be saved as a web archive.",
    );

    public static readonly png = new PageExportFormat(
        EngineExportFormat.Png,
        "png",
        "PNG Image",
        "Couldn’t Save Portrait Capture",
    );

    /** The longest name, before its extension, an exported page is saved as. */
    private static readonly maximumNameLength = 120;

    /** What a page with neither title nor host is saved as. */
    private static readonly fallbackName = "Web Page";

    /** Characters a Windows or Mac file name can't hold, which a saved name replaces with a dash. */
    private static readonly unsafeCharacters = /[\x00-\x1F\x7F/\\:*?"<>|]+/g;

    // #endregion

    // #region Variables

    /** What the engine exports. */
    public readonly exportFormat: EngineExportFormat;

    /** The file's extension, without its dot. */
    public readonly pathExtension: string;

    /** The kind of file the Save As dialog names. */
    public readonly description: string;

    /** The notice's first sentence when the page can't be saved this way. */
    public readonly failureSummary: string;

    // #endregion

    // #region Constructors

    private constructor(
        exportFormat: EngineExportFormat,
        pathExtension: string,
        description: string,
        failureSummary: string,
    ) {
        this.exportFormat = exportFormat;
        this.pathExtension = pathExtension;
        this.description = description;
        this.failureSummary = failureSummary;
    }

    // #endregion

    // #region Actions - Naming

    /**
     * The name the Save As dialog proposes for `live` saved this way: its
     * title, else its host, else "Web Page", made safe for a file name, as
     * the Mac's `PageLiveState.suggestedFilename(pathExtension:)` makes it.
     */
    public suggestedName(live: PageLiveState): string {
        const source = this.normalized(live.title) ?? this.normalized(this.hostOf(live.url));
        let candidate = (source ?? PageExportFormat.fallbackName)
            .replace(PageExportFormat.unsafeCharacters, "-")
            .split(/\s+/)
            .filter((word) => word.length > 0)
            .join(" ")
            .replace(/\.+$/, "");
        const suffix = `.${this.pathExtension.toLowerCase()}`;
        if (candidate.toLowerCase().endsWith(suffix)) candidate = candidate.slice(0, -suffix.length);
        candidate = candidate.slice(0, PageExportFormat.maximumNameLength).trim();
        return `${candidate || PageExportFormat.fallbackName}.${this.pathExtension}`;
    }

    private normalized(value: string | null): string | null {
        const trimmed = value?.trim() ?? "";
        return trimmed.length > 0 ? trimmed : null;
    }

    private hostOf(url: string | null): string | null {
        if (!url || !URL.canParse(url)) return null;
        return new URL(url).hostname || null;
    }

    // #endregion
}

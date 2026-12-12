import { EnginePresentationResponder, ExportPage, type PageExported, PageExportFailure } from "@ohm/contracts";
import type { OhmKernel } from "@ohm/core-client";

import { PageExportError } from "./PageExportError";

// #region Types

/** An export the window waits on, settled by the engine's `PageExported` or by its time running out. */
interface WaitingExport {
    readonly resolve: (document: Uint8Array) => void;
    readonly reject: (error: PageExportError) => void;
    readonly timer: ReturnType<typeof setTimeout>;
}

// #endregion

/**
 * The window's page exports, as the Mac's `EnginePage.export(_:)` waits for
 * one: each asks the page's engine for its document (`ExportPage`) and
 * settles when the engine presents `PageExported` for that export, with the
 * document or the failure the core words.
 */
export class PageExports extends EnginePresentationResponder {
    // #region Static Variables

    /** The exports this window's document waits on. */
    public static readonly shared = new PageExports();

    /**
     * How long an export waits, a little past the engine's own 45 seconds,
     * so one whose page went before it answered still settles.
     */
    private static readonly waitLimit = 50_000;

    // #endregion

    // #region Variables

    private readonly waiting = new Map<string, WaitingExport>();

    // #endregion

    // #region Constructors

    private constructor() {
        super();
    }

    // #endregion

    // #region Actions - Exporting

    /** The document of the page `pageId` names, in `format`, once its engine has made it. */
    public export(core: OhmKernel, pageId: string, format: ExportPage["format"], width = 0): Promise<Uint8Array> {
        const exportId = crypto.randomUUID();
        return new Promise<Uint8Array>((resolve, reject) => {
            const timer = setTimeout(
                () => this.settle(exportId, new PageExportError(PageExportFailure.timedOut.message)),
                PageExports.waitLimit,
            );
            this.waiting.set(exportId, { resolve, reject, timer });
            void core.request(ExportPage({ pageId, exportId, format, width })).then(
                (started) => {
                    if (!started) this.settle(exportId, new PageExportError(PageExportError.pageUnavailable));
                },
                () => this.settle(exportId, new PageExportError(PageExportError.pageUnavailable)),
            );
        });
    }

    /** The engine finished the export it presents: its waiting export takes the document or the failure. */
    public override pageExported(presentation: PageExported): void {
        if (presentation.document) {
            const waiting = this.waiting.get(presentation.exportId);
            if (!waiting) return;
            this.waiting.delete(presentation.exportId);
            clearTimeout(waiting.timer);
            waiting.resolve(presentation.document);
            return;
        }
        const failure = presentation.failure ?? PageExportFailure.failed;
        this.settle(presentation.exportId, new PageExportError(failure.message));
    }

    /** Ends the export `exportId` names with `error`, if it still waits. */
    private settle(exportId: string, error: PageExportError): void {
        const waiting = this.waiting.get(exportId);
        if (!waiting) return;
        this.waiting.delete(exportId);
        clearTimeout(waiting.timer);
        waiting.reject(error);
    }

    // #endregion
}

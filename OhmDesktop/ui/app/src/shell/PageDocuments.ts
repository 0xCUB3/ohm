import type { CopiedLink } from "@ohm/contracts";

import type { Session } from "../Session";
import { WindowNotices } from "../WindowNotices";
import { PageExportError } from "./PageExportError";
import { PageExportFormat } from "./PageExportFormat";
import { PageExports } from "./PageExports";

/**
 * Saves and prints the pages a window shows once the core has asked it to,
 * as the Mac's `BrowserPage` exports a PDF or web archive and prints: the
 * engine makes the document, the system's Save As dialog asks where it
 * goes, suggesting the page's name in the Downloads folder, and the host
 * writes it there; printing goes through the engine's print preview, which
 * prints a document that runs no script too. A cancel says nothing; a
 * failure is a notice, never an alert, as `BrowserPage.postFailureNotice`
 * posts it.
 */
export class PageDocuments {
    // #region Static Variables

    /** The notice's first sentence when a page can't be printed. */
    private static readonly printFailure = "The page couldn’t be printed.";

    /** Why printing didn't start, as the Mac says when it can't prepare a page for printing. */
    private static readonly printUnprepared = "The page could not be prepared for printing.";

    /** Why a chosen file wasn't saved. */
    private static readonly unwritten = "The file couldn’t be written.";

    // #endregion

    // #region Variables

    private readonly session: Session;

    /** The pages getting ready to print, which a second Print leaves be, as `BrowserPage.preparingPrint` does. */
    private readonly printing = new Set<string>();

    // #endregion

    // #region Constructors

    public constructor(session: Session) {
        this.session = session;
    }

    // #endregion

    // #region Actions - Saving

    /** Saves the page `pageId` names as a PDF where the person chooses. */
    public exportAsPdf(pageId: string): void {
        void this.save(pageId, PageExportFormat.pdf);
    }

    /** Saves the page `pageId` names as a web archive where the person chooses. */
    public saveAsWebArchive(pageId: string): void {
        void this.save(pageId, PageExportFormat.webArchive);
    }

    private async save(pageId: string, format: PageExportFormat): Promise<void> {
        const { core, shell } = this.session;
        const page = core.state.pages.get(pageId);
        if (!shell || !page?.live.url) return;
        const name = format.suggestedName(page.live);
        try {
            const document = await PageExports.shared.export(core, pageId, format.exportFormat);
            const saved = await shell.saveFile(name, format.description, format.pathExtension, document);
            if (!saved.saved && saved.path !== null) throw new PageExportError(PageDocuments.unwritten);
        } catch (error) {
            this.postFailure(format.failureSummary, error);
        }
    }

    // #endregion

    // #region Actions - Sharing

    /** Shares the page's Super Copy address, as the Mac's BrowserPage.sharePage does. */
    public share(pageId: string, link: CopiedLink): void {
        const { core, shell } = this.session;
        const page = core.state.pages.get(pageId);
        if (shell && page) void shell.share({ title: page.live.title ?? "", address: link });
    }

    // #endregion

    // #region Actions - Printing

    /** Prints the page `pageId` names through the engine's print preview over the window. */
    public print(pageId: string): void {
        void this.printPage(pageId);
    }

    private async printPage(pageId: string): Promise<void> {
        const { core, shell } = this.session;
        if (!shell || !core.state.pages.get(pageId)?.live.url || this.printing.has(pageId)) return;
        this.printing.add(pageId);
        try {
            if (!(await shell.printPage(pageId))) throw new PageExportError(PageDocuments.printUnprepared);
        } catch (error) {
            this.postFailure(PageDocuments.printFailure, error);
        } finally {
            this.printing.delete(pageId);
        }
    }

    // #endregion

    // #region Actions - Notices

    /** Says what failed, `summary`, and why, as one notice. */
    private postFailure(summary: string, error: unknown): void {
        const reason = error instanceof Error && error.message ? error.message : PageExportError.pageUnavailable;
        WindowNotices.shared.post({
            message: `${summary} ${reason}`,
            symbol: "exclamationmark.triangle",
            announcesFailure: true,
        });
    }

    // #endregion
}

import { ExternalLocalDocument, OpenTab, TabPlacement } from "@ohm/contracts";
import type { OhmKernel, ShellFileFilter } from "@ohm/core-client";

import type { Session } from "./Session";

/**
 * Documents on this computer a window opens, as the Mac's
 * `BrowserCommandActions.openFile` opens them: the files the person picks
 * in the system's Open dialog open as tabs in the Space the window showed
 * when they asked, one after another after the tab it shows, the last
 * shown. The dialog offers what the Mac's
 * `BrowserPageArchiveFormat.openableContentTypes` offers for Chromium: web
 * pages, PDFs, text, images and the engine's own archive, MHTML, every kind
 * together first, as Windows' Open dialogs offer them.
 */
export class LocalDocuments {
    // #region Static Variables

    /** The Open dialog's title, as the Mac's panel is titled. */
    private static readonly title = "Open File";

    private static readonly kinds: readonly ShellFileFilter[] = [
        { description: "Web Pages", extensions: ["html", "htm", "xhtml", "xht"] },
        { description: "PDF Documents", extensions: ["pdf"] },
        { description: "Text Documents", extensions: ["txt"] },
        { description: "Images", extensions: ["png", "jpg", "jpeg", "gif", "webp", "avif", "bmp", "svg", "ico"] },
        { description: "Web Archives", extensions: ["mhtml", "mht"] },
    ];

    private static readonly filters: readonly ShellFileFilter[] = [
        { description: "All Documents", extensions: LocalDocuments.kinds.flatMap((kind) => kind.extensions) },
        ...LocalDocuments.kinds,
    ];

    // #endregion

    // #region Variables

    private readonly session: Session;

    // #endregion

    // #region Constructors

    public constructor(session: Session) {
        this.session = session;
    }

    // #endregion

    // #region Actions - Opening

    /** Asks for documents in the Open dialog and opens the ones the core accepts in the Space the window shows. */
    public async choose(): Promise<void> {
        const { core, shell, windowId, workspaceId } = this.session;
        const window = core.state.windows.get(windowId);
        const spaceId = window?.shownSpaceId;
        if (!shell || !spaceId) return;
        const urls = await shell.openFiles(LocalDocuments.title, LocalDocuments.filters);
        let afterTabId = window.shownTabs.find((shown) => shown.spaceId === spaceId)?.tabId ?? null;
        for (const address of urls) {
            const url = URL.parse(address);
            if (!url || !(await LocalDocuments.accepts(core, url))) continue;
            const tabId = crypto.randomUUID();
            const opened = await core.sendQuietly(
                OpenTab({
                    workspaceId,
                    windowId,
                    spaceId,
                    tabId,
                    content: { address: url.href, view: null, title: null },
                    placement: TabPlacement.current,
                    afterTabId,
                    shows: true,
                    placesAsNewTab: false,
                    savesInSavedFolder: false,
                }),
            );
            if (opened) afterTabId = tabId;
        }
    }

    /** Whether the core opens the file address `url` as a document on this computer. */
    public static async accepts(core: OhmKernel, url: URL): Promise<boolean> {
        const facts = {
            isFile: true,
            hasUser: url.username.length > 0,
            hasPath: url.pathname.length > 1,
            host: url.hostname || null,
        };
        return (await core.query(ExternalLocalDocument({ facts }))).accepted;
    }

    // #endregion
}

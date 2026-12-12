import { type CopiedLink, ToastNotice } from "@ohm/contracts";
import { CoreStatus, type ShellTransport } from "@ohm/core-client";

import { WindowNotices } from "./WindowNotices";

/**
 * The clipboard a window copies to, and the notice that says so, as the
 * Mac's `BrowserChromeState.copy` does. Ohm's Chromium owns the clipboard
 * inside Ohm; a development browser has its own. An address goes only as
 * the core's `CopiedLink` carries it, so it leaves Ohm through Super Copy.
 * Each copy is one write, and only a write the clipboard took shows the
 * core's notice for it.
 */
export class WindowClipboard {
    // #region Variables

    private readonly shell: ShellTransport | null;

    // #endregion

    // #region Constructors

    public constructor(shell: ShellTransport | null) {
        this.shell = shell;
    }

    // #endregion

    // #region Actions - Copying

    /** Copies each link's address, one to a line. */
    public copyLinks(links: readonly CopiedLink[]): void {
        if (links.length === 0) return;
        this.copy(links.map((link) => link.cleanedUrl).join("\n"), ToastNotice.copiedUrl);
    }

    /** Copies a link as Markdown, as the core escaped it. */
    public copyMarkdown(link: CopiedLink): void {
        this.copy(link.markdown, ToastNotice.copiedUrl);
    }

    /** Copies plain text, such as a page's title or an answer the palette gives. */
    public copyText(text: string): void {
        if (text.length === 0) return;
        this.copy(text, ToastNotice.copied);
    }

    private copy(text: string, notice: ToastNotice): void {
        void this.write(text).then((written) => {
            // A clipboard that refused the text says nothing was copied, as the notice would claim.
            if (written) WindowNotices.shared.post({ message: notice.text, symbol: notice.symbol });
        });
    }

    /** Puts `text` on the clipboard, answering whether the clipboard took it. */
    private async write(text: string): Promise<boolean> {
        if (this.shell) return (await this.shell.copy(text)).status === CoreStatus.ok;
        return navigator.clipboard.writeText(text).then(
            () => true,
            () => false,
        );
    }

    // #endregion
}

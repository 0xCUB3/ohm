import type { ShellTransport } from "@ohm/core-client";

/**
 * A finished download's saved file, which the desktop's shell opens or shows
 * in its folder where the core asks the window to take it, as the Mac's
 * `BrowserFileDestinationOpener` does.
 */
export class DownloadedFile {
    // #region Variables

    private readonly shell: ShellTransport;
    private readonly path: string;

    // #endregion

    // #region Constructors

    public constructor(shell: ShellTransport, path: string) {
        this.shell = shell;
        this.path = path;
    }

    // #endregion

    // #region Actions - Destinations

    /** Opens the file in the app the system chose for it. */
    public open(): void {
        void this.shell.openDownload(this.path);
    }

    /** Shares the saved file via the system sheet. */
    public share(title: string): void {
        void this.shell.share({ title, files: [this.path] });
    }

    /** Shows the file in its folder. */
    public reveal(): void {
        void this.shell.showDownload(this.path);
    }

    // #endregion
}

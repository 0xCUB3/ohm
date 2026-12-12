import { QuickWindowRequest } from "../quick-window/QuickWindowRequest";
import type { Session } from "../Session";
import { Quitting } from "./Quitting";

/**
 * The window Ohm's Chromium hosts this interface in, which only the shell
 * opens and closes, as the Mac's `BrowserMacWindows` does, with the other
 * windows it opens from here. A development browser's window is the
 * browser's own, so it does none of these.
 */
export class HostWindow {
    // #region Variables

    private readonly session: Session;

    // #endregion

    // #region Constructors

    public constructor(session: Session) {
        this.session = session;
    }

    // #endregion

    // #region Actions - Windows

    /** Opens another browser window. */
    public openNew(): void {
        void this.session.shell?.window("new");
    }

    /** Opens a disposable window over the given Space, as the Mac's openBlankWindow does. */
    public openBlank(spaceId: string | null): void {
        const { shell, core, workspaceId } = this.session;
        if (!shell || !spaceId) return;
        const space = core.state.space(workspaceId, spaceId);
        if (space) void shell.openBlankWindow(space.id, space.profileId);
    }

    /** Asks the window to close, as Alt+F4 does: the window tells the core before it goes. */
    public requestClose(): void {
        void this.session.shell?.window("requestClose");
    }

    /**
     * Brings the one private window forward, or opens it, with `url` to open
     * in a new tab there when given, as the Mac's `openPrivateWindow` and
     * `openInPrivateWindow` do.
     */
    public openPrivate(url: string | null): void {
        void this.session.shell?.openPrivateWindow(url);
    }

    /**
     * Opens a Quick Window over this window, in `spaceId`, which loads `input`
     * or starts empty, as the Mac's `openQuickWindow` does.
     */
    public async openQuick(spaceId: string, input: string | null): Promise<boolean> {
        const { shell, core, workspaceId, windowId } = this.session;
        if (!shell) return false;
        const isPrivate = core.state.workspaces.get(workspaceId)?.kind.isPrivate ?? false;
        const request = new QuickWindowRequest({ workspaceId, windowId, spaceId, isPrivate, pageId: null, input });
        return request.open(shell).catch(() => false);
    }

    /** Puts the window away in the taskbar, as the Window menu's Minimize does. */
    public minimize(): void {
        void this.session.shell?.window("minimize");
    }

    /** Fills the screen with the window, or gives it its size back while it does, as the Window menu's Zoom does. */
    public zoom(): void {
        void this.session.shell?.window("maximize");
    }

    /** Enters full screen, or leaves it, as View's Enter Full Screen does. */
    public toggleFullScreen(): void {
        void this.session.shell?.toggleFullScreen();
    }

    /** Brings every Ohm window in front of other apps' windows, this one on top, as the Window menu's does. */
    public bringAllToFront(): void {
        void this.session.shell?.bringAllToFront();
    }

    /** Quits Ohm, asking first as quitting does, as the application menu's Quit Ohm does. */
    public quit(): void {
        void Quitting.of(this.session).quit();
    }

    // #endregion
}

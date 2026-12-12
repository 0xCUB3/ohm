import { ExternalWebLink, OpenTab, RouteExternalLink, RouteLocalDocument, TabPlacement } from "@ohm/contracts";
import type { OhmKernel, ShellTransport } from "@ohm/core-client";

import { LocalDocuments } from "./LocalDocuments";
import { QuickWindowRequest } from "./quick-window/QuickWindowRequest";
import type { Session } from "./Session";
import { SpaceAccess } from "./spaces/SpaceAccess";

// #region Types

/** Where the core places what another app handed Ohm: the window, unless it would open one, and the Space. */
interface ExternalPlacement {
    readonly windowId: string | null;
    readonly opensWindow: boolean;
    readonly spaceId: string | null;
}

// #endregion

/**
 * BrowserMacExternalOpening, as Windows opens what another app hands Ohm:
 * the links and documents Windows passes chrome.exe when Ohm is their
 * handler, or someone runs it with them. The shell hands them to the window
 * in use with how the windows stack, front first, and that window opens
 * them where the core places them: the frontmost window over the person's
 * own Spaces, in the Space the core routes a link to, or in a Quick Window
 * over the app it came from where the person has links open there, or for a
 * document the Space that window shows. The engine leaves what comes forward
 * to the interface: the window a link or document opened in, or the Quick
 * Window, which opens in front. Unlocking a Space that asks for it stays
 * here, since it asks the person.
 */
export class ExternalOpening {
    // #region Static Variables

    /** The scheme of an address that names a file on this computer, as `URL` spells it. */
    private static readonly fileScheme = "file:";

    // #endregion

    // #region Variables

    private readonly session: Session;
    private readonly shell: ShellTransport;
    /** Opens run one after another, in the order Windows handed them over. */
    private queue: Promise<void>;
    /** What the shell calls with each new batch while this window hears them. */
    private readonly hears: (urls: readonly string[], stack: readonly string[]) => void;

    // #endregion

    // #region Constructors

    private constructor(session: Session, shell: ShellTransport) {
        this.session = session;
        this.shell = shell;
        this.queue = Promise.resolve();
        this.hears = (urls, stack): void => this.enqueue(urls, stack);
    }

    // #endregion

    // #region Actions - Hearing

    /**
     * Starts `session`'s window hearing what other apps hand Ohm, and takes
     * any a launch brought before a window could open them. Answers the call
     * that stops it hearing more.
     */
    public static hear(session: Session): () => void {
        const shell = session.shell;
        if (!shell) return (): void => {};
        return new ExternalOpening(session, shell).start();
    }

    private start(): () => void {
        this.shell.onOpenExternal = this.hears;
        void this.shell.takeLaunchOpens().then(({ urls, stack }) => {
            if (urls.length) this.enqueue(urls, stack);
        });
        return (): void => this.stop();
    }

    private stop(): void {
        if (this.shell.onOpenExternal === this.hears) this.shell.onOpenExternal = undefined;
    }

    private enqueue(urls: readonly string[], stack: readonly string[]): void {
        this.queue = this.queue.then(() => this.open(urls, stack)).catch(() => undefined);
    }

    // #endregion

    // #region Actions - Opening

    /** Whether the core accepts this as a web link handed to Ohm from another app. */
    public static async acceptsLink(core: OhmKernel, url: URL): Promise<boolean> {
        const scheme = url.protocol.replace(/:$/, "");
        return (await core.query(ExternalWebLink({ scheme, host: url.hostname || null }))).accepted;
    }

    /** Opens `urls`: the documents together, then each link in turn. */
    private async open(urls: readonly string[], frontFirst: readonly string[]): Promise<void> {
        const { session } = this;
        const { core } = session;
        // The core names windows by their identities, which the shell spells in capitals.
        const stack = frontFirst.map((id) => id.toLowerCase());
        if (!stack.includes(session.windowId)) stack.push(session.windowId);
        const documents: string[] = [];
        const links: string[] = [];
        for (const address of urls) {
            const url = URL.parse(address);
            if (!url) continue;
            if (url.protocol === ExternalOpening.fileScheme) {
                if (await LocalDocuments.accepts(core, url)) documents.push(url.href);
            } else {
                if (await ExternalOpening.acceptsLink(core, url)) links.push(url.href);
            }
        }
        if (documents.length) await this.openDocuments(documents, stack);
        for (const link of links) await this.openLink(link, stack);
    }

    /**
     * Opens a link from another app as a tab in the window and Space the core
     * routes it to, after the tab that window shows there, and brings the window
     * forward; or, where the core routes it to a Quick Window, in one over the
     * app it came from, in that Space, as the Mac's opens it. The core never
     * routes one to a locked Space, so the unlock only confirms the Space is
     * still open to this process.
     */
    private async openLink(url: string, stack: readonly string[]): Promise<void> {
        const placement = await this.session.core.query(RouteExternalLink({ windowIds: stack, url }));
        const windowId = this.windowOf(placement);
        if (!placement.spaceId || !(await this.unlocked(placement.spaceId))) return;
        if (placement.opensQuickWindow && (await this.openQuickWindow(windowId, placement.spaceId, url))) return;
        const opened = await this.openTab(windowId, placement.spaceId, url, this.shownTab(windowId, placement.spaceId));
        if (opened) await this.present(windowId);
    }

    /**
     * Opens documents another app handed Ohm as tabs, one after another, in
     * the Space the frontmost window shows, unlocking it first when it asks.
     */
    private async openDocuments(urls: readonly string[], stack: readonly string[]): Promise<void> {
        const placement = await this.session.core.query(RouteLocalDocument({ windowIds: stack }));
        const windowId = this.windowOf(placement);
        if (!placement.spaceId || !(await this.unlocked(placement.spaceId))) return;
        let after = this.shownTab(windowId, placement.spaceId);
        let opened = false;
        for (const url of urls) {
            const tabId = await this.openTab(windowId, placement.spaceId, url, after);
            if (!tabId) continue;
            after = tabId;
            opened = true;
        }
        if (opened) await this.present(windowId);
    }

    /** The window an open lands in: the one the core places it in, or this one where the core would open a window. */
    private windowOf(placement: ExternalPlacement): string {
        return placement.windowId && !placement.opensWindow ? placement.windowId : this.session.windowId;
    }

    private async unlocked(spaceId: string): Promise<boolean> {
        const { session } = this;
        const space = session.core.state.workspaces.get(session.workspaceId)?.spaces.get(spaceId);
        return !!space && (await SpaceAccess.shared.unlockSpace(session, space));
    }

    /** The tab `windowId` shows in `spaceId`, which a new tab there follows. */
    private shownTab(windowId: string, spaceId: string): string | null {
        return (
            this.session.core.state.windows.get(windowId)?.shownTabs.find((shown) => shown.spaceId === spaceId)
                ?.tabId ?? null
        );
    }

    /** Opens `url` as a tab the window shows, answering the tab, or null when the core refused it. */
    private async openTab(
        windowId: string,
        spaceId: string,
        url: string,
        afterTabId: string | null,
    ): Promise<string | null> {
        const { session } = this;
        const tabId = crypto.randomUUID();
        try {
            await session.core.send(
                OpenTab({
                    workspaceId: session.workspaceId,
                    windowId,
                    spaceId,
                    tabId,
                    content: { address: url, view: null, title: null },
                    placement: TabPlacement.current,
                    afterTabId,
                    shows: true,
                    placesAsNewTab: false,
                    savesInSavedFolder: false,
                }),
            );
            return tabId;
        } catch {
            return null;
        }
    }

    /**
     * Opens `url` in a Quick Window in `spaceId`, beside the browser window
     * `windowId`, over the window the person was in in the app it came from.
     * Answers whether it opened.
     */
    private openQuickWindow(windowId: string, spaceId: string, url: string): Promise<boolean> {
        const request = new QuickWindowRequest({
            workspaceId: this.session.workspaceId,
            windowId,
            spaceId,
            isPrivate: false,
            pageId: null,
            input: url,
        });
        return request.open(this.shell, true);
    }

    /** Brings the window an open landed in forward, and Ohm with it. */
    private async present(windowId: string): Promise<void> {
        await this.session.shell?.focusWindow(windowId.toUpperCase());
    }

    // #endregion
}

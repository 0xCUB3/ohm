import {
    EngineCapability,
    type EngineCommand,
    type EngineEvent,
    NavigationCommitted,
    NavigationFinished,
    NavigationStarted,
    PageIconChanged,
    PageMediaActivity,
    PageMixedContent,
    PageStateChanged,
} from "@ohm/contracts";
import type { CoreTransport, DevSocketTransport, EngineBindingHandler, RegisteredEngine } from "@ohm/core-client";

import type { AnswerDelay } from "./AnswerDelay";
import { DevEngineCommands } from "./DevEngineCommands";
import { DevPage } from "./DevPage.svelte";
import { DevPageRequests } from "./DevPageRequests";
import { DevTransport } from "./DevTransport";
import { FindSnapshotFixture } from "./FindSnapshotFixture";
import type { PageLifecycleSnapshotFixture } from "./PageLifecycleSnapshotFixture";
import type { PeekSnapshotFixture } from "./PeekSnapshotFixture";
import type { ShellStandIn } from "./ShellSnapshotFixture";
import type { ShortcutSnapshotFixture } from "./ShortcutSnapshotFixture";
import type { SiteControlsSnapshotFixture } from "./SiteControlsSnapshotFixture";
import { SiteIcon } from "./SiteIcon";
import type { WebsiteDataSnapshotFixture } from "./WebsiteDataSnapshotFixture";

/**
 * The engine the interface runs against in an ordinary browser: each page is
 * a frame, sandboxed without its own origin, pop-ups, dialogs or downloads.
 * It answers every command the core issues it as an engine binding does,
 * reports what a frame lets it know, and answers the page requests it can
 * answer truthfully (`DevPageRequests`). Ohm's Chromium replaces it in the
 * product; it exists so the interface is built against the real core and
 * engine contract.
 */
export class DevEngine implements EngineBindingHandler {
    // #region Static Variables

    /**
     * What the engine offers beyond what every engine must, each one it can
     * answer truthfully for a sandboxed frame: find, which finds nothing it
     * can count; zoom, which its page cards draw; unloading pages, which come
     * back by loading their address; pop-ups, permissions and downloads, which
     * a sandboxed frame never starts; pages that move between windows, as
     * every window of the document draws the same frames; extensions, of
     * which every profile has none; leaving a page, which a frame may not
     * refuse; and the sound a page plays, of which a frame reports none.
     */
    private static readonly offered: readonly EngineCapability[] = [
        EngineCapability.find,
        EngineCapability.zoom,
        EngineCapability.pageResidency,
        EngineCapability.popups,
        EngineCapability.workspaceTransfer,
        EngineCapability.downloads,
        EngineCapability.permissions,
        EngineCapability.extensions,
        EngineCapability.beforeUnload,
        EngineCapability.audioSpectrum,
    ];

    // #endregion

    // #region Variables

    private readonly held = new Map<string, DevPage>();
    private readonly listeners = new Set<() => void>();
    private readonly commands: DevEngineCommands;
    private readonly requests: DevPageRequests;
    private changes = 0;

    /** Controlled searches, present only in an isolated snapshot run. */
    public readonly findFixture: FindSnapshotFixture | null;

    /** Native navigation reports for the opt-in transient-page scenes. */
    public pageLifecycleSnapshot?: PageLifecycleSnapshotFixture;

    /** Simulated link presentations, installed only for the Peek snapshot scene. */
    public peekSnapshot?: PeekSnapshotFixture;

    /** Records keyboard routing in the session requested by the shortcut snapshot scenes. */
    public shortcutSnapshot?: ShortcutSnapshotFixture;

    /** Extra engine readings requested by the Site Controls snapshot session. */
    public siteControlsSnapshot?: SiteControlsSnapshotFixture;

    /** The website data a Settings snapshot session asked the engine to keep. */
    public websiteDataSnapshot?: WebsiteDataSnapshotFixture;

    /**
     * What stands in for the shell's readings in a snapshot session that asked
     * for it (`ShellSnapshotFixture`), null in every other session.
     */
    public shellStandIn: ShellStandIn | null;

    /** The pages the engine holds, by identity, which page cards show as frames. */
    public get pages(): ReadonlyMap<string, DevPage> {
        return this.held;
    }

    /** What the engine offers beyond the capabilities every engine registers with. */
    public get capabilities(): readonly EngineCapability[] {
        return DevEngine.offered;
    }

    /** Counts each change to the pages, for views to follow. */
    public get version(): number {
        return this.changes;
    }

    // #endregion

    // #region Constructors

    public constructor() {
        this.findFixture = new URLSearchParams(location.search).has("findSnapshotFixture")
            ? FindSnapshotFixture.install()
            : null;
        this.commands = new DevEngineCommands(this);
        this.requests = new DevPageRequests(this);
        this.shellStandIn = null;
    }

    // #endregion

    // #region Actions - Commands

    /** Does what the core asks, as it was issued. */
    public run(command: EngineCommand, engine: RegisteredEngine): void {
        this.siteControlsSnapshot?.bind(engine);
        this.commands.perform(command, engine);
    }

    // #endregion

    // #region Actions - Transport

    /**
     * The development bridge the core runs over, with this engine answering
     * what the interface asks its pages, and what the core sends back held
     * back by `delay`.
     */
    public carrying(bridge: DevSocketTransport, delay: AnswerDelay): CoreTransport {
        return new DevTransport(bridge, this.requests, delay);
    }

    // #endregion

    // #region Actions - Pages

    /** Makes a frame for the page `pageId` names. */
    public open(pageId: string): DevPage {
        const page = new DevPage(pageId);
        this.held.set(pageId, page);
        this.changed();
        return page;
    }

    /** Lets the page `pageId` names go, answering it, or nothing when the engine holds no such page. */
    public close(pageId: string): DevPage | undefined {
        const page = this.held.get(pageId);
        if (!page) return undefined;
        page.close();
        this.held.delete(pageId);
        this.changed();
        return page;
    }

    /**
     * Loads `url` in `page` and reports the navigation, as a frame shows it
     * at once: started, committed, the page's state with its host as its
     * title, and finished. Then the site's icon, once the engine has read it.
     * A newer load of the page, or its closing, supersedes this one, which
     * then reports nothing further.
     */
    public async load(page: DevPage, url: string, engine: RegisteredEngine): Promise<void> {
        const load = page.load(url);
        this.changed();
        const pageId = page.id;
        const report = async (event: EngineEvent): Promise<void> => {
            if (page.isCurrent(load)) await engine.report(event);
        };
        const secure = url.startsWith("https:");
        const title = URL.canParse(url) ? new URL(url).hostname || url : url;
        const snapshot = {
            url,
            pendingUrl: null,
            title,
            isLoading: false,
            security: {
                cryptographicScheme: secure,
                connectionJudged: secure,
                certificateError: false,
                engineWarns: false,
                mixedContent: PageMixedContent.None,
                maliciousContent: false,
                errorPage: false,
            },
            media: PageMediaActivity.None,
        };
        if (this.pageLifecycleSnapshot) {
            await this.pageLifecycleSnapshot.load(pageId, url, snapshot, report);
        } else {
            await report(NavigationStarted({ pageId, url, sameDocument: false }));
            await report(NavigationCommitted({ pageId, url, sameDocument: false }));
            await report(PageStateChanged({ pageId, snapshot }));
            await report(NavigationFinished({ pageId, url, title }));
        }
        const icon = await new SiteIcon(url).read();
        if (icon && page.keepIcon(load, icon)) await report(PageIconChanged({ pageId, url, accent: null }));
    }

    /** Shows `page` at `factor` times its size. */
    public zoom(page: DevPage, factor: number): void {
        page.setZoom(factor);
        this.changed();
    }

    // #endregion

    // #region Actions - Listening

    /** Calls `listener` after each change to the pages; answers the call that stops it. */
    public subscribe(listener: () => void): () => void {
        this.listeners.add(listener);
        return (): void => {
            this.listeners.delete(listener);
        };
    }

    private changed(): void {
        this.changes += 1;
        for (const listener of this.listeners) listener();
    }

    // #endregion
}

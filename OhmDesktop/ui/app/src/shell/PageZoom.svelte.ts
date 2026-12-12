import { SvelteMap } from "svelte/reactivity";

import {
    type CommandContext,
    type PagePhase,
    PerformCommand,
    SavedSiteZoom,
    ShortcutCommand,
    ZoomPage,
} from "@ohm/contracts";
import type { CoreState, ShellTransport } from "@ohm/core-client";

import type { Session } from "../Session";
import { WindowNotices } from "../WindowNotices";
import { DeveloperTools } from "./DeveloperTools/DeveloperTools";

// #region Types

interface ZoomPages {
    readonly livePageIds: ReadonlySet<string>;
}

interface ZoomPreference {
    readonly address: string | null;
    readonly phase: PagePhase;
    readonly defaultFactor: number;
    readonly siteRevision: number;
    readonly ownsPage: boolean;
    readonly previewsViewport: boolean;
}

// #endregion

/**
 * Follows the device's default zoom and each profile's site choices, as the
 * Mac's `BrowserPageZoomSession` does. The engine reports the factor each
 * page actually shows, which the core uses to take the next step.
 */
export class PageZoom {
    // #region Static Variables

    /** The notice that says where a zoom went, which the next zoom replaces. */
    private static readonly noticeKey = "page-zoom";

    // #endregion

    // #region Variables

    private readonly session: Session;
    private readonly pages: ZoomPages;
    private readonly developerTools: DeveloperTools;
    private readonly factors = new SvelteMap<string, number>();
    private readonly preferences = new Map<string, ZoomPreference>();
    private readonly applying = new Map<string, Promise<void>>();
    private readonly steps = new Map<string, Promise<void>>();
    /** Manual zooms for addresses such as local files that have no saved site zoom. */
    private readonly transient = new Map<string, number>();

    // #endregion

    // #region Constructors

    public constructor(session: Session, pages: ZoomPages) {
        this.session = session;
        this.pages = pages;
        this.developerTools = DeveloperTools.of(session);
        $effect(() => {
            const shell = session.shell;
            if (!shell) return;
            shell.onPageZoom = (pageId, factor) => this.engineChanged(shell, pageId, factor);
            return () => {
                shell.onPageZoom = undefined;
                this.preferences.clear();
            };
        });
        $effect(() => {
            const { shell, state } = session;
            const visible = pages.livePageIds;
            if (shell) this.follow(shell, state, visible);
        });
    }

    // #endregion

    // #region Actions - Zoom

    /** The engine's live factor, or null until it answers. */
    public factor(pageId: string): number | null {
        return this.factors.get(pageId) ?? null;
    }

    /** Zooms the page to `factor` and says so as `percent`, once its engine has. */
    public apply(pageId: string, factor: number, percent: number): void {
        this.transient.set(pageId, factor);
        const applying = this.zoom(pageId, factor, percent).catch(() => undefined);
        this.applying.set(pageId, applying);
        void applying.then(() => {
            if (this.applying.get(pageId) === applying) this.applying.delete(pageId);
        });
    }

    /** Waits for each wheel step to reach the page before reading the factor for the next step. */
    public step(pageId: string, zoomIn: boolean, context: () => CommandContext): void {
        const command = zoomIn ? ShortcutCommand.zoomIn : ShortcutCommand.zoomOut;
        const step = (this.steps.get(pageId) ?? Promise.resolve())
            .then(async () => {
                await this.applying.get(pageId);
                if (!this.pages.livePageIds.has(pageId)) return;
                await this.session.core.sendQuietly(PerformCommand({ command, context: context() }));
                await this.applying.get(pageId);
            })
            .catch(() => undefined);
        this.steps.set(pageId, step);
        void step.then(() => {
            if (this.steps.get(pageId) === step) this.steps.delete(pageId);
        });
    }

    private async zoom(pageId: string, factor: number, percent: number): Promise<void> {
        if (!(await this.session.core.request(ZoomPage({ pageId, factor })))) return;
        if (!this.session.shell) this.factors.set(pageId, factor);
        const label = `${percent}%`;
        WindowNotices.shared.post({
            message: label,
            symbol: "textformat.size",
            key: PageZoom.noticeKey,
            accessibilityLabel: `Page zoom ${label}`,
        });
    }

    // #endregion

    // #region Actions - Following Preferences

    private follow(shell: ShellTransport, state: CoreState, visible: ReadonlySet<string>): void {
        const defaultFactor = state.pagePreferences.defaultZoom;
        const siteRevision = state.siteZoomRevision;
        const { role, windowId } = this.session;
        for (const pageId of this.preferences.keys()) {
            const page = state.pages.get(pageId);
            if (page?.phase.holdsEnginePage && (visible.has(pageId) || (page.tabId && page.windowId === windowId))) {
                continue;
            }
            this.preferences.delete(pageId);
            this.factors.delete(pageId);
            this.transient.delete(pageId);
        }
        for (const page of state.pages.values()) {
            if (!page.phase.holdsEnginePage) continue;
            const shown = visible.has(page.id);
            const ownsPage = role.opensCoreWindow
                ? page.windowId === windowId && (shown || page.tabId !== null)
                : shown;
            if (!shown && !ownsPage) continue;
            const previewsViewport = ownsPage && this.developerTools.previewsViewport(page.id);
            const address = page.live.url ?? page.live.pendingUrl;
            const previous = this.preferences.get(page.id);
            if (previous?.address !== address) this.transient.delete(page.id);
            if (
                previous?.address === address &&
                previous.phase === page.phase &&
                previous.defaultFactor === defaultFactor &&
                previous.siteRevision === siteRevision &&
                previous.ownsPage === ownsPage &&
                previous.previewsViewport === previewsViewport
            ) {
                continue;
            }
            const preference = { address, phase: page.phase, defaultFactor, siteRevision, ownsPage, previewsViewport };
            this.preferences.set(page.id, preference);
            void this.synchronize(shell, page.id, preference).catch(() => undefined);
        }
    }

    private async synchronize(shell: ShellTransport, pageId: string, preference: ZoomPreference): Promise<void> {
        const { address, defaultFactor, ownsPage, previewsViewport } = preference;
        const core = this.session.core;
        const saved = ownsPage && address ? await core.query(SavedSiteZoom({ pageId, url: address })) : null;
        if (this.preferences.get(pageId) !== preference) return;
        const live = await shell.pageZoom(pageId);
        if (this.preferences.get(pageId) !== preference) return;
        if (live !== null) this.report(pageId, live);
        if (!ownsPage) return;
        const transient = saved?.host ? undefined : this.transient.get(pageId);
        const factor = previewsViewport ? 1 : (saved?.factor ?? transient ?? defaultFactor);
        if (transient === defaultFactor) this.transient.delete(pageId);
        if (live === null || Math.abs(live - factor) > Number.EPSILON * factor) {
            await core.request(ZoomPage({ pageId, factor }));
        }
    }

    private engineChanged(shell: ShellTransport, pageId: string, factor: number): void {
        this.report(pageId, factor);
        const preference = this.preferences.get(pageId);
        // A navigation can reset the engine's zoom after the core has published the new address.
        if (preference?.ownsPage) void this.synchronize(shell, pageId, preference).catch(() => undefined);
    }

    private report(pageId: string, factor: number): void {
        if (this.preferences.has(pageId)) this.factors.set(pageId, factor);
    }

    // #endregion
}

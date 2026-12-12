import {
    type Change,
    type EngineDownload,
    EngineDownloadChanged,
    EngineDownloadState,
    type EngineEvent,
    ExportFormat,
    ExportWorkspace,
    type Intent,
    NavigationCommitted,
    NavigationFinished,
    NavigationStarted,
    OpenTab,
    PageHistoryReported,
    type PageSnapshot,
    PageSnapshotStatics,
    PageStateChanged,
    ReleasePage,
    TabPlacement,
} from "@ohm/contracts";
import type { RegisteredEngine } from "@ohm/core-client";

import type { Session } from "../Session";
import { WindowSettings } from "../settings/WindowSettings";

/** Delivers the native navigation reports and measures interface traffic in the flags scenes. */
export class PageLifecycleSnapshotFixture {
    // #region Variables

    /** The isolated workspace and its core. */
    private readonly session: Session;

    /** The binding reporting downloads in this scene. */
    private readonly engine: RegisteredEngine;

    /** The download currently reporting its transfer. */
    private transfer: EngineDownload | null = null;

    /** The breakdown of intents the interface sent during the observation. */
    private readonly intentCounts = new Map<Intent["$kind"], number>();

    /** All intents the interface sent during the observation. */
    private intents = 0;

    /** The peak number of transient pages present in a published batch. */
    private peak = 0;

    /** Whether the scene is observing lifecycle traffic. */
    private measuring = false;

    /** The transient pages present in the isolated workspace. */
    private get transientIds(): string[] {
        return [...this.session.core.state.pages.values()]
            .filter((page) => page.workspaceId === this.session.workspaceId && page.tabId === null)
            .map((page) => page.id);
    }

    // #endregion

    // #region Constructors

    /** Observes the actual core client and its applied batches. */
    private constructor(session: Session, engine: RegisteredEngine) {
        this.session = session;
        this.engine = engine;
        const { core } = session;
        const send = core.send.bind(core);
        core.send = (intent: Intent): Promise<readonly Change[]> => {
            if (this.measuring) {
                this.intents++;
                this.intentCounts.set(intent.$kind, (this.intentCounts.get(intent.$kind) ?? 0) + 1);
            }
            return send(intent);
        };
        core.state.subscribe(() => {
            if (this.measuring) this.peak = Math.max(this.peak, this.transientIds.length);
        });
    }

    // #endregion

    // #region Actions - Scenes

    /** Exposes the observer only in the development session that asked for it. */
    public static install(session: Session, engine: RegisteredEngine): PageLifecycleSnapshotFixture {
        const fixture = new PageLifecycleSnapshotFixture(session, engine);
        Object.assign(globalThis, { ohmPageLifecycleSnapshotFixture: fixture });
        return fixture;
    }

    /** Opens Settings through the window's action, which the snapshot shell does not bind to a key. */
    public openSettings(): void {
        WindowSettings.of(this.session)?.open();
    }

    /** Counts intents and simultaneous pages during one observation. */
    public begin(): void {
        this.intents = 0;
        this.intentCounts.clear();
        this.peak = this.transientIds.length;
        this.measuring = true;
    }

    /** Reads the current observation without interrupting it. */
    public read(): {
        intents: number;
        peak: number;
        pages: number;
        byIntent: Partial<Record<Intent["$kind"], number>>;
    } {
        return {
            intents: this.intents,
            peak: this.peak,
            pages: this.transientIds.length,
            byIntent: Object.fromEntries(this.intentCounts),
        };
    }

    /** Releases the one embedded page from outside its owner. */
    public async release(): Promise<void> {
        const [pageId] = this.transientIds;
        if (!pageId) throw new Error("There is no embedded page to release.");
        await this.session.core.send(ReleasePage({ pageId, keepsState: false }));
    }

    /** Drives the normal automatic restore path by showing a tab with a saved address and no page. */
    public async showUnloadedTab(address: string): Promise<string> {
        const { core, workspaceId, windowId } = this.session;
        const spaceId = core.state.windows.get(windowId)?.shownSpaceId;
        if (!spaceId) throw new Error("The window has no shown Space.");
        const tabId = crypto.randomUUID();
        await core.send(
            OpenTab({
                workspaceId,
                spaceId,
                windowId,
                tabId,
                content: { address, view: null, title: null },
                placement: TabPlacement.current,
                afterTabId: null,
                shows: true,
                placesAsNewTab: false,
                savesInSavedFolder: false,
            }),
        );
        return tabId;
    }

    /** Reads the workspace's exported session data while the transient page is still open. */
    public async exportHasTransient(): Promise<boolean> {
        const { core, workspaceId } = this.session;
        const { contents } = await core.query(ExportWorkspace({ workspaceId, format: ExportFormat.browserData }));
        const exported = new TextDecoder().decode(contents);
        return this.transientIds.some((id) => exported.includes(id)) || exported.includes("ohm://flags/");
    }

    /** Reports a download from the tab whose restored page is live. */
    public async startDownload(tabId: string): Promise<void> {
        const { core, workspaceId } = this.session;
        const page = [...core.state.pages.values()].find((page) => page.tabId === tabId);
        const profileId = page && core.state.space(workspaceId, page.spaceId)?.profileId;
        if (!page || !profileId) throw new Error("The download's page is missing.");
        this.transfer = {
            downloadId: crypto.randomUUID(),
            profileId,
            sourcePageId: page.id,
            filename: "notes.pdf",
            path: null,
            received: 0n,
            total: 4096n,
            startedAt: new Date(),
            restored: false,
            paused: false,
            state: EngineDownloadState.Downloading,
            warning: null,
            interruption: null,
            failureDetail: null,
            approvalToken: "",
            canPause: false,
            canResume: false,
        };
        await this.progressDownload(0);
    }

    /** Reports progress on the same download so its badge is not acknowledged again. */
    public async progressDownload(received: number): Promise<void> {
        if (!this.transfer) throw new Error("The fixture has no download.");
        await this.engine.report(EngineDownloadChanged({ download: { ...this.transfer, received: BigInt(received) } }));
    }

    // #endregion

    // #region Actions - Reports

    /** Reports loading, commit, finish and the settled title as the native binding does. */
    public async load(
        pageId: string,
        url: string,
        snapshot: PageSnapshot,
        report: (event: EngineEvent) => Promise<void>,
    ): Promise<void> {
        await report(NavigationStarted({ pageId, url, sameDocument: false }));
        await report(
            PageStateChanged({
                pageId,
                snapshot: { ...PageSnapshotStatics.blank, pendingUrl: url, isLoading: true },
            }),
        );
        await report(NavigationCommitted({ pageId, url, sameDocument: false }));
        await report(NavigationFinished({ pageId, url, title: "" }));
        await report(PageStateChanged({ pageId, snapshot }));
        await report(
            PageHistoryReported({
                pageId,
                entries: [{ id: crypto.randomUUID(), url, title: snapshot.title }],
                current: 0,
            }),
        );
    }

    // #endregion
}

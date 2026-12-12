import { SvelteMap } from "svelte/reactivity";

import {
    type CommandPageFacts,
    EnginePresentationResponder,
    type InspectorClosed,
    type InspectorLayoutChanged,
    type InspectorPanel,
    type PageArea,
    type SavePortraitCapture,
    type SelectDeveloperViewport,
} from "@ohm/contracts";

import type { Session } from "../../Session";
import { WindowNotices } from "../../WindowNotices";
import { PageExportFormat } from "../PageExportFormat";
import { DeveloperCaptures } from "./DeveloperCaptures";
import type { DeveloperPageModel } from "./DeveloperPageModel.svelte";
import { DeveloperPageState } from "./DeveloperPageState.svelte";
import { PortraitCapture } from "./PortraitCapture";

// #region Types

type DeveloperPageFacts = Pick<CommandPageFacts, "canCapture" | "hasDeveloperViewport" | "isDeveloperModeEnabled">;

// #endregion

/** The window's developer tools and the transient presentation each live page remembers. */
export class DeveloperTools extends EnginePresentationResponder {
    // #region Static Variables

    private static readonly windows = new WeakMap<Session, DeveloperTools>();

    // #endregion

    // #region Variables

    private readonly session: Session;
    private readonly retained = new Map<string, DeveloperPageState>();
    private readonly shown = new SvelteMap<string, DeveloperPageModel>();

    public get offersImageClipboard(): boolean {
        return this.session.shell?.canCopyImage ?? false;
    }

    // #endregion

    // #region Constructors

    private constructor(session: Session) {
        super();
        this.session = session;
        session.core.state.subscribe(() => this.removeClosedPages());
    }

    // #endregion

    // #region Actions - Pages

    public static of(session: Session): DeveloperTools {
        const existing = this.windows.get(session);
        if (existing) return existing;
        const tools = new DeveloperTools(session);
        this.windows.set(session, tools);
        return tools;
    }

    public state(pageId: string): DeveloperPageState {
        const retained = this.retained.get(pageId) ?? new DeveloperPageState();
        this.retained.set(pageId, retained);
        return retained;
    }

    public show(page: DeveloperPageModel): () => void {
        this.shown.set(page.pageId, page);
        return () => {
            if (this.shown.get(page.pageId) === page) this.shown.delete(page.pageId);
        };
    }

    /** Whether the visible page is using a fixed CSS viewport at 100% zoom. */
    public previewsViewport(pageId: string): boolean {
        return !!this.shown.get(pageId)?.state.viewport;
    }

    public facts(pageId: string | null): DeveloperPageFacts {
        const page = pageId ? this.shown.get(pageId) : null;
        return {
            canCapture: page?.canCaptureRegion ?? false,
            hasDeveloperViewport: !!page?.state.viewport,
            isDeveloperModeEnabled: page?.visible ?? false,
        };
    }

    public toggle(pageId: string): void {
        this.shown.get(pageId)?.toggle();
    }

    public toggleCapture(pageId: string): void {
        this.shown.get(pageId)?.toggleCapture();
    }

    public selectViewport(action: SelectDeveloperViewport): void {
        this.shown.get(action.pageId)?.selectViewport(action.preset);
    }

    public inspect(pageId: string, panel: InspectorPanel | null): void {
        void this.state(pageId).inspect(this.session.core, pageId, panel);
    }

    public override inspectorLayoutChanged(report: InspectorLayoutChanged): void {
        const state = this.retained.get(report.pageId);
        if (state) state.inspectorRevision++;
    }

    public override inspectorClosed(report: InspectorClosed): void {
        this.retained.get(report.pageId)?.inspectorClosed();
    }

    private removeClosedPages(): void {
        for (const pageId of this.retained.keys()) {
            if (!this.session.core.state.pages.has(pageId)) this.retained.delete(pageId);
        }
    }

    // #endregion

    // #region Actions - Images

    public async copyFullPage(pageId: string): Promise<void> {
        const { shell } = this.session;
        const page = this.shown.get(pageId);
        if (!shell?.canCopyImage || !page?.isCurrent) return;
        try {
            await shell.copyImage(page.fullPageImage());
            WindowNotices.shared.post({ message: "Full Page Capture Copied", symbol: "camera" });
        } catch {
            WindowNotices.shared.postFailure("Couldn’t Capture Full Page");
        }
    }

    public async savePortrait(action: SavePortraitCapture): Promise<void> {
        const { core, shell } = this.session;
        const { pageId, width } = action;
        const page = core.state.pages.get(pageId);
        const shown = this.shown.get(pageId);
        if (!shell || !page || !shown?.isCurrent) return;
        const format = PageExportFormat.png;
        const name = format.suggestedName(page.live);
        try {
            const pageImage = await shown.fullPageImage(width);
            const portrait = await PortraitCapture.frame(pageImage, width);
            if (!this.shown.get(pageId)?.isCurrent) return;
            const saved = await shell.saveFile(name, format.description, format.pathExtension, portrait);
            if (saved.saved) WindowNotices.shared.post({ message: "Portrait Capture Saved", symbol: "camera" });
            if (!saved.saved && saved.path !== null) WindowNotices.shared.postFailure(format.failureSummary);
        } catch {
            WindowNotices.shared.postFailure(format.failureSummary);
        }
    }

    public async captureRegion(pageId: string, area: PageArea): Promise<void> {
        const { core, shell } = this.session;
        if (!shell || !this.shown.get(pageId)?.canCaptureRegion) return;
        try {
            await shell.copyImage(DeveloperCaptures.shared.capture(core, pageId, area));
            WindowNotices.shared.post({ message: "Capture Copied", symbol: "camera" });
        } catch {
            WindowNotices.shared.postFailure("Couldn’t Capture Page");
        }
    }

    // #endregion
}

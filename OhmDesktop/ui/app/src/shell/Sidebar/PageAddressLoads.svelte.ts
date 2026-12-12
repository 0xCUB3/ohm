import { getContext, setContext } from "svelte";
import { SvelteMap, SvelteSet } from "svelte/reactivity";

import {
    DesignMotion,
    EnginePresentationResponder,
    type PageContentPainted,
    type PageLoadingChanged,
    type PageLoadProgressed,
    type PageNavigationCommitted,
    type PageNavigationFailed,
    type PageNavigationStarted,
    type PageRendererGone,
    type PageState,
    type PageViewClosed,
    type PageViewUnavailable,
} from "@ohm/contracts";

// #region Types

interface PageLoad {
    readonly active: boolean;
    readonly progress: number;
}

// #endregion

/** The page's determinate address fill and first-paint readiness, as on BrowserWebPageSurface. */
export class PageAddressLoads extends EnginePresentationResponder {
    // #region Static Variables

    private static readonly context = Symbol();
    private static readonly minimumFill = 0.04;
    // WebContents can publish its initial sample just before it announces the navigation.
    private static readonly initialEngineProgress = 0.1;

    // #endregion

    // #region Variables

    private readonly loads = new SvelteMap<string, PageLoad>();
    private readonly starting = new Set<string>();
    private readonly committed = new SvelteSet<string>();
    private readonly painted = new SvelteMap<string, boolean>();
    private readonly paintWaits = new Map<string, ReturnType<typeof setTimeout>>();

    // #endregion

    // #region Constructors

    public constructor() {
        super();
        setContext(PageAddressLoads.context, this);
        $effect(() => () => {
            for (const wait of this.paintWaits.values()) clearTimeout(wait);
            this.paintWaits.clear();
        });
    }

    // #endregion

    // #region Actions - Presentation

    public static withinWindow(): PageAddressLoads | undefined {
        return getContext(PageAddressLoads.context);
    }

    /** The Mac fills at least the leading edge while a navigation is in progress. */
    public fill(page: PageState): number {
        return this.isLoading(page) ? this.progress(page.id) : 0;
    }

    /** The latest determinate fill, including between load end and first paint. */
    public progress(pageId: string): number {
        return Math.max(PageAddressLoads.minimumFill, this.loads.get(pageId)?.progress ?? 0);
    }

    /** A new embed waits for first paint or load end, and a resident page stays revealed. */
    public reveals(page: PageState): boolean {
        return !this.isLoading(page) || (this.hasPainted(page.id) && !!page.live.url);
    }

    /** Whether the engine page painted or had its full first-paint window to draw. */
    public hasPainted(pageId: string): boolean {
        return this.painted.get(pageId) === true;
    }

    /** The engine has committed a document, which a provisional address cannot establish. */
    public hasCommitted(pageId: string): boolean {
        return this.committed.has(pageId);
    }

    /** A start report can arrive before the core publishes the new navigation. */
    public isLoading(page: PageState): boolean {
        return this.loads.get(page.id)?.active ?? page.live.isLoading;
    }

    // #endregion

    // #region Actions - Reports

    public override pageNavigationStarted(report: PageNavigationStarted): void {
        const progress = this.starting.delete(report.pageId) ? PageAddressLoads.initialEngineProgress : 0;
        this.loads.set(report.pageId, { active: true, progress });
    }

    public override pageLoadingChanged(report: PageLoadingChanged): void {
        this.setLoading(report.pageId, report.isLoading);
    }

    public override pageNavigationCommitted(report: PageNavigationCommitted): void {
        const { pageId, isLoading } = report;
        this.setLoading(pageId, isLoading);
        if (this.committed.has(pageId)) return;
        this.committed.add(pageId);
        // A committed empty page may never report contentful paint, as in BrowserPage.awaitFirstPaint.
        if (!this.hasPainted(pageId)) {
            this.paintWaits.set(
                pageId,
                setTimeout(() => this.notePaint(pageId), DesignMotion.pageFirstPaintWaitMilliseconds),
            );
        }
    }

    public override pageLoadProgressed(report: PageLoadProgressed): void {
        const load = this.loads.get(report.pageId);
        // The engine orders reports with starts and stops per WebContents. Its
        // progress notification carries no navigation ID of its own.
        if (report.progress === PageAddressLoads.initialEngineProgress) {
            this.starting.add(report.pageId);
        } else {
            this.starting.delete(report.pageId);
        }
        if (!load?.active || !Number.isFinite(report.progress) || report.progress <= load.progress) return;
        this.loads.set(report.pageId, { active: true, progress: Math.min(1, report.progress) });
    }

    public override pageNavigationFailed(report: PageNavigationFailed): void {
        this.setLoading(report.pageId, false);
    }

    public override pageContentPainted(report: PageContentPainted): void {
        this.notePaint(report.pageId);
    }

    public override pageRendererGone(report: PageRendererGone): void {
        this.forget(report.pageId);
    }

    public override pageViewClosed(report: PageViewClosed): void {
        this.forget(report.pageId);
    }

    public override pageViewUnavailable(report: PageViewUnavailable): void {
        this.forget(report.pageId);
    }

    private setLoading(pageId: string, loading: boolean): void {
        const previous = this.loads.get(pageId);
        if (loading && previous?.active) return;
        const initial = this.starting.delete(pageId);
        const progress = loading ? (initial ? PageAddressLoads.initialEngineProgress : 0) : (previous?.progress ?? 0);
        this.loads.set(pageId, { active: loading, progress });
    }

    private forget(pageId: string): void {
        this.cancelPaintWait(pageId);
        this.starting.delete(pageId);
        this.committed.delete(pageId);
        this.painted.delete(pageId);
        this.loads.delete(pageId);
    }

    private notePaint(pageId: string): void {
        this.cancelPaintWait(pageId);
        this.painted.set(pageId, true);
    }

    private cancelPaintWait(pageId: string): void {
        clearTimeout(this.paintWaits.get(pageId));
        this.paintWaits.delete(pageId);
    }

    // #endregion
}

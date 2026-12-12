import { SvelteMap, SvelteSet } from "svelte/reactivity";

import {
    AnswerInfoBar,
    EnginePresentationResponder,
    type InfoBarAnswer,
    type InfoBarRemoved,
    type InfoBarShown,
    type PageViewClosed,
} from "@ohm/contracts";
import type { OhmKernel } from "@ohm/core-client";

import type { Session } from "../../Session";

/**
 * The bars the engine raised over the window's pages, as the Mac's
 * `BrowserPage` keeps `engineInfoBars` and `minimizedInfoBarIDs`: each shows
 * until the person answers it or the engine takes it down, and a bar that
 * reports something lasting can be hidden until the person comes back to its
 * page.
 */
export class WindowInfoBars extends EnginePresentationResponder {
    // #region Variables

    private readonly core: OhmKernel;
    private readonly bars: SvelteMap<string, readonly InfoBarShown[]>;
    private readonly minimized: SvelteMap<string, SvelteSet<number>>;

    // #endregion

    // #region Constructors

    /** Starts with no bars, for the window `session` opens. */
    public constructor(session: Session) {
        super();
        this.core = session.core;
        this.bars = new SvelteMap();
        this.minimized = new SvelteMap();
    }

    // #endregion

    // #region Actions - Reading

    /** The bars the page shows now, oldest first, less those the person hid. */
    public shown(pageId: string): readonly InfoBarShown[] {
        const hidden = this.minimized.get(pageId);
        const bars = this.bars.get(pageId) ?? [];
        return hidden ? bars.filter((bar) => !hidden.has(bar.infoBarId)) : bars;
    }

    // #endregion

    // #region Actions - Answering

    /**
     * Answers a bar, as the Mac's `BrowserPage.respond(to:with:)`: the engine
     * takes the bar down itself once it has the answer, and one it no longer
     * holds goes at once.
     */
    public answer(bar: InfoBarShown, answer: InfoBarAnswer): void {
        void this.core.request(AnswerInfoBar({ pageId: bar.pageId, infoBarId: bar.infoBarId, answer })).then(
            (taken) => {
                if (!taken) this.remove(bar.pageId, bar.infoBarId);
            },
            () => this.remove(bar.pageId, bar.infoBarId),
        );
    }

    /** Hides a bar that reports something lasting until the person comes back to its page. */
    public minimize(bar: InfoBarShown): void {
        if (!bar.minimizable) return;
        const hidden = this.minimized.get(bar.pageId) ?? new SvelteSet<number>();
        hidden.add(bar.infoBarId);
        this.minimized.set(bar.pageId, hidden);
    }

    /** The page left the screen: the bars the person hid show again when they come back to it. */
    public restoreMinimized(pageId: string): void {
        this.minimized.delete(pageId);
    }

    private remove(pageId: string, infoBarId: number): void {
        const bars = this.bars.get(pageId);
        if (bars) {
            const left = bars.filter((bar) => bar.infoBarId !== infoBarId);
            if (left.length > 0) this.bars.set(pageId, left);
            else this.bars.delete(pageId);
        }
        this.minimized.get(pageId)?.delete(infoBarId);
    }

    // #endregion

    // #region Actions - Engine reports

    /** A bar with no message asks nothing, so there is none to show. */
    public override infoBarShown(report: InfoBarShown): void {
        if (!report.message) return;
        const bars = this.bars.get(report.pageId) ?? [];
        if (bars.some((bar) => bar.infoBarId === report.infoBarId)) return;
        this.bars.set(report.pageId, [...bars, report]);
    }

    public override infoBarRemoved(report: InfoBarRemoved): void {
        this.remove(report.pageId, report.infoBarId);
    }

    public override pageViewClosed(report: PageViewClosed): void {
        this.bars.delete(report.pageId);
        this.minimized.delete(report.pageId);
    }

    // #endregion
}

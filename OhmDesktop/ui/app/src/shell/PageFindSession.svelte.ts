import {
    DescribeFindCompletion,
    type FindBarReading,
    FindBarStatus,
    type FindFinished,
    FindInPage,
    type PageLiveState,
} from "@ohm/contracts";
import { CoreRejection, type OhmKernel, ShellRequestNotSent } from "@ohm/core-client";

// #region Types

interface Completion {
    readonly generation: number;
    readonly report: FindFinished;
}

// #endregion

/** The input and asynchronous reading for one hosted page's find bar. */
export class PageFindSession {
    // #region Static Variables

    private static readonly timeout = 5000;

    // #endregion

    // #region Variables

    private readonly core: OhmKernel;
    private readonly pageId: string;
    private document: string | null;
    private pendingDocument: string | null;
    private generation: number;
    private deadline: ReturnType<typeof setTimeout> | null;
    private queued: Completion | null;
    private clearing: Promise<void> | null;
    /** Clear requests whose zero-match presentation has not reached this window. */
    private pendingClearReports = 0;
    private needsClear: boolean;
    private describing: boolean;
    private lastQuery: string;

    /** Whether the find bar is open on its page. */
    public presented: boolean;
    /** The field's text, updated before either bridge answers. */
    public query: string;
    /** The latest reading for the search. */
    public reading: FindBarReading;
    /** Each request for the field while the bar shows. */
    public focusRequest: number;
    /** Whether opening the bar gives the field the keyboard. */
    public focusesQueryField: boolean;

    private get queryToRepeat(): string {
        return this.presented ? this.query : this.lastQuery;
    }

    /** Whether the page has a query it can step through again. */
    public get canFindAgain(): boolean {
        return this.queryToRepeat.length > 0;
    }

    // #endregion

    // #region Constructors

    /** Opens a new session on a window's hosted page, with no search. */
    public constructor(core: OhmKernel, pageId: string, live: PageLiveState) {
        this.core = core;
        this.pageId = pageId;
        this.document = live.url;
        this.pendingDocument = live.pendingUrl;
        this.generation = 0;
        this.deadline = null;
        this.queued = null;
        this.clearing = null;
        this.needsClear = false;
        this.describing = false;
        this.lastQuery = $state("");
        this.presented = $state(false);
        this.query = $state("");
        this.reading = $state.raw<FindBarReading>({ status: FindBarStatus.idle, count: null });
        this.focusRequest = $state(0);
        this.focusesQueryField = $state(true);
    }

    // #endregion

    // #region Actions - Editing

    /** Takes the keyboard even when the find bar already shows. */
    public present(): void {
        this.presented = true;
        this.focusesQueryField = true;
        this.focusRequest++;
    }

    /** Reopens for a repeat without taking the page's keyboard focus. */
    public findAgain(backwards: boolean): void {
        const query = this.queryToRepeat;
        if (!query.length) return;
        if (!this.presented) {
            this.focusesQueryField = false;
            this.presented = true;
        }
        this.search(query, backwards);
    }

    /** Clears the highlight and invalidates results from before the close. */
    public dismiss(): void {
        // A page moved here can still show a search from its previous window.
        this.needsClear ||= this.presented;
        this.closeBar();
        if (this.needsClear) this.clear();
    }

    /** Starts typing or stepping locally, and asks the engine to search. */
    public search(query: string, backwards = false): void {
        this.invalidate();
        const generation = this.generation;
        this.query = query;
        if (query.length) this.lastQuery = query;
        this.reading = { status: query.length ? FindBarStatus.searching : FindBarStatus.idle, count: null };
        if (!query.length) {
            this.clear();
            return;
        }
        void this.requestSearch(generation, query, backwards);
    }

    private clear(): void {
        this.clearing ??= this.clearHighlights();
    }

    private async clearHighlights(): Promise<void> {
        let generation: number;
        do {
            generation = this.generation;
            const signal = AbortSignal.timeout(PageFindSession.timeout);
            this.pendingClearReports++;
            const accepted = await this.request("", false, signal);
            if (accepted) this.needsClear = false;
            if (accepted === false) this.consumeClearReport();
            // A second dismissal during a failed clear still needs its turn.
            // A new query will replace the highlights, and a handed-off page belongs to its new window.
        } while (this.needsClear && this.query.length === 0 && this.generation !== generation);
        this.clearing = null;
    }

    private async requestSearch(generation: number, query: string, backwards: boolean): Promise<void> {
        // Order the commands and drop searches retired while waiting. Native
        // result presentations travel separately from command replies.
        if (this.clearing) await this.clearing;
        if (generation !== this.generation) return;
        this.needsClear = true;
        this.deadline = setTimeout(() => this.unavailable(generation), PageFindSession.timeout);
        if (!(await this.request(query, backwards, AbortSignal.timeout(PageFindSession.timeout))))
            this.unavailable(generation);
    }

    private async request(query: string, backwards: boolean, signal: AbortSignal): Promise<boolean | null> {
        try {
            return await this.core.request(
                FindInPage({ pageId: this.pageId, query, backwards, caseSensitive: false }),
                signal,
            );
        } catch (error) {
            // Only a request handed to the browser can still produce a late result.
            return error instanceof ShellRequestNotSent ? false : null;
        }
    }

    // #endregion

    // #region Actions - Reading

    /** Describes the final report for the current search, one question per page at a time. */
    public finished(report: FindFinished): void {
        // Chromium sends one zero for each clear, in engine report order. Its
        // reply can time out while that zero is still on the way to this window.
        if (report.matches === 0 && this.consumeClearReport()) return;
        if (this.clearing || this.reading.status !== FindBarStatus.searching) return;
        // A result with matches belongs to a search. Earlier clears whose
        // reports were lost can no longer contribute a result on this stream.
        this.pendingClearReports = 0;
        this.queued = { generation: this.generation, report };
        void this.describe();
    }

    private consumeClearReport(): boolean {
        if (this.pendingClearReports === 0) return false;
        this.pendingClearReports--;
        return true;
    }

    private async describe(): Promise<void> {
        const next = this.queued;
        if (this.describing || !next) return;
        this.queued = null;
        this.describing = true;
        try {
            const { matches, activeMatch } = next.report;
            const reading = await this.core.query(DescribeFindCompletion({ matches, activeMatch }));
            this.settle(next.generation, reading);
        } catch (error) {
            if (!(error instanceof CoreRejection)) throw error;
            this.unavailable(next.generation);
        } finally {
            this.describing = false;
            void this.describe();
        }
    }

    private unavailable(generation: number): void {
        this.settle(generation, { status: FindBarStatus.unavailable, count: null });
    }

    private settle(generation: number, reading: FindBarReading): void {
        if (generation !== this.generation || this.reading.status !== FindBarStatus.searching) return;
        this.invalidate();
        this.reading = reading;
    }

    // #endregion

    // #region Actions - Navigation

    /** Invalidates a search when a new document starts or replaces the old one. */
    public observe(live: PageLiveState): void {
        const navigated =
            live.url !== this.document || (live.pendingUrl !== null && live.pendingUrl !== this.pendingDocument);
        this.document = live.url;
        this.pendingDocument = live.pendingUrl;
        if (navigated) this.dismiss();
    }

    /** Drops local state when the page leaves this window. */
    public reset(): void {
        this.needsClear = false;
        this.pendingClearReports = 0;
        this.closeBar();
    }

    private closeBar(): void {
        this.invalidate();
        this.presented = false;
        this.query = "";
        this.reading = { status: FindBarStatus.idle, count: null };
    }

    private invalidate(): void {
        this.generation++;
        if (this.deadline !== null) clearTimeout(this.deadline);
        this.deadline = null;
        this.queued = null;
    }

    // #endregion
}

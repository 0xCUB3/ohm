import { FindFinished, type FindInPage } from "@ohm/contracts";

// #region Types

/** Where the development engine publishes its simulated completion. */
interface FindReports {
    finished(report: FindFinished): void;
}

// #endregion

/** Supplies controlled engine completions in the isolated snapshot session. */
export class FindSnapshotFixture {
    // #region Variables

    private readonly reports: Set<FindReports>;
    private pending: FindInPage | null;

    // #endregion

    // #region Constructors

    /** Starts a development fixture with no search or listener. */
    private constructor() {
        this.reports = new Set();
        this.pending = null;
    }

    // #endregion

    // #region Actions - Searching

    /** Exposes controlled completion in the session that requested Find fixtures. */
    public static install(): FindSnapshotFixture {
        const fixture = new FindSnapshotFixture();
        Object.assign(globalThis, { ohmFindSnapshotFixture: fixture });
        return fixture;
    }

    /** Records the most recent simulated engine search for the harness. */
    public search(request: FindInPage): boolean {
        this.pending = request.query.length ? request : null;
        if (!this.pending) this.report(request, 0, 0);
        return true;
    }

    /** Completes the pending search with the engine's native count fields. */
    public complete(matches: number | null, activeMatch: number): boolean {
        const request = this.pending;
        if (!request) return false;
        this.pending = null;
        this.report(request, matches, activeMatch);
        return true;
    }

    private report(request: FindInPage, matches: number | null, activeMatch: number): void {
        const report = FindFinished({ pageId: request.pageId, matches, activeMatch });
        for (const listener of this.reports) listener.finished(report);
    }

    /** Delivers fixture reports to the mounted window. */
    public attach(reports: FindReports): void {
        this.reports.add(reports);
    }

    /** Stops delivering reports after the window is put away. */
    public detach(reports: FindReports): void {
        this.reports.delete(reports);
    }

    // #endregion
}

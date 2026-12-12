import type { WebsiteDataRead } from "@ohm/contracts";
import type { OhmKernel } from "@ohm/core-client";

/** Takes the core's asynchronous site-data read and erasure results once per request. */
export class SiteDataAnswers {
    // #region Static Variables

    /** How long the core has to report completion. */
    private static readonly wait = 60_000;

    // #endregion

    // #region Variables

    /** The connection publishing the request results. */
    private readonly core: OhmKernel;

    // #endregion

    // #region Constructors

    /** Follows the same core connection that sent the request. */
    public constructor(core: OhmKernel) {
        this.core = core;
    }

    // #endregion

    // #region Actions - Reading results

    /** Whether the erasure completed and cleared all requested data. */
    public async deletion(requestId: string): Promise<boolean> {
        return (await this.answer(this.core.state.deletions, requestId)) ?? false;
    }

    /** The sites found by the read, or null when the core never reports back. */
    public websiteData(requestId: string): Promise<WebsiteDataRead | null> {
        return this.answer(this.core.state.websiteDataReads, requestId);
    }

    /** Takes the result out of the core read model and stops listening after completion or timeout. */
    private answer<T>(answers: Map<string, T>, requestId: string): Promise<T | null> {
        return new Promise((resolve) => {
            const settle = (): boolean => {
                if (!answers.has(requestId)) return false;
                const found = answers.get(requestId) as T;
                answers.delete(requestId);
                stop();
                clearTimeout(timer);
                resolve(found);
                return true;
            };
            const stop = this.core.state.subscribe(settle);
            const timer = setTimeout(() => {
                stop();
                resolve(null);
            }, SiteDataAnswers.wait);
            settle();
        });
    }

    // #endregion
}

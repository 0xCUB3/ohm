import type { PageCaptured } from "@ohm/contracts";

import type { PageStills } from "./PageStills";

/** A window request for pixels or proof that the page has drawn. */
export abstract class PageCapture {
    // #region Abstract Methods

    /** Whether this request timed out and can be replaced. */
    public abstract expiredAt(now: number): boolean;

    /** Whether this request already asks for the page's still. */
    public abstract captures(pageId: string): boolean;

    /** Consumes the engine's answer once the window has claimed it. */
    public abstract receive(stills: PageStills, captured: PageCaptured): void;

    /** Lets the request go when the window closes. */
    public abstract cancel(): void;

    // #endregion
}

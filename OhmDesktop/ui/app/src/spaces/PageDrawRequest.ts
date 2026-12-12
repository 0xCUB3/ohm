import { PageCapture } from "./PageCapture";

/** A capture that tells the newly shown card when its live page can replace its still. */
export class PageDrawRequest extends PageCapture {
    // #region Variables

    private readonly done: () => void;

    // #endregion

    // #region Constructors

    /** Holds the completion that releases the waiting card and its timer. */
    public constructor(done: () => void) {
        super();
        this.done = done;
    }

    // #endregion

    // #region Actions - Capture

    /** The draw wait has its own timeout, independent of still captures. */
    public expiredAt(_now: number): boolean {
        return false;
    }

    /** Waiting for a draw does not reserve a page's still capture. */
    public captures(_pageId: string): boolean {
        return false;
    }

    /** The engine answered, so the live surface can take the still's place. */
    public receive(): void {
        this.done();
    }

    /** Release the wait when the window closes. */
    public cancel(): void {
        this.done();
    }

    // #endregion
}

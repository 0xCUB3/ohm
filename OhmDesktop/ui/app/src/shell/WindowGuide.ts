import { GettingStartedGuide } from "../guide/GettingStartedGuide.svelte";
import type { Session } from "../Session";
import type { WindowContents } from "./WindowContents.svelte";

/**
 * The window's way to Getting Started, as the Mac's Help menu opens it: the
 * guide tab the Space the window shows already keeps, or a new one among its
 * saved tabs.
 */
export class WindowGuide {
    // #region Variables

    private readonly session: Session;
    private readonly contents: WindowContents;

    // #endregion

    // #region Constructors

    public constructor(session: Session, contents: WindowContents) {
        this.session = session;
        this.contents = contents;
    }

    // #endregion

    // #region Actions - Opening

    /** Shows Getting Started in the Space the window shows. */
    public open(): void {
        const space = this.contents.space;
        if (space) void GettingStartedGuide.open(this.session, space.id);
    }

    // #endregion
}

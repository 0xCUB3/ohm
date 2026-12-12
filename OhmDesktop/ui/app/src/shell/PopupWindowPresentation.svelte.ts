import { untrack } from "svelte";

import type { OfferedWindowAdopted } from "@ohm/contracts";

import { QuickWindowRequest } from "../quick-window/QuickWindowRequest";
import type { Session } from "../Session";

/**
 * Presents the windows pages asked for that the core adopted as Quick Window
 * pages, as the Mac's `BrowserPopupWindowPresentation` does: a sign-in popup
 * opens as a Quick Window over the window its opener is in, showing the
 * popup's own page, which keeps its opener and closes the window when it
 * closes itself. A Quick Window presents only requests from its own page,
 * though every window's read model hears every adoption. The opener opens
 * the frame, and that frame claims and moves its own page.
 */
export class PopupWindowPresentation {
    // #region Variables

    private readonly session: Session;
    private readonly ownsQuickPage: (sourcePageId: string) => boolean;

    // #endregion

    // #region Constructors

    /** Starts presenting popups; make it while a component initializes. */
    public constructor(session: Session, ownsQuickPage: (sourcePageId: string) => boolean = () => false) {
        this.session = session;
        this.ownsQuickPage = ownsQuickPage;
        $effect(() => this.presentAdopted());
    }

    // #endregion

    // #region Actions - Presenting

    private presentAdopted(): void {
        const adoptedWindows = this.session.state.adoptedWindows;
        for (const [pageId, adopted] of adoptedWindows) {
            if (adopted.shellWindowId !== null || adopted.windowId !== this.session.windowId) continue;
            const owns = adopted.sourceIsQuickWindow
                ? this.ownsQuickPage(adopted.sourcePageId)
                : this.session.role.opensCoreWindow;
            if (!owns) continue;
            adoptedWindows.delete(pageId);
            untrack(() => void this.present(adopted));
        }
    }

    private async present(adopted: OfferedWindowAdopted): Promise<void> {
        const { core, shell } = this.session;
        const isPrivate =
            core.state.workspaces.get(adopted.workspaceId)?.kind.isPrivate ?? this.session.quick?.isPrivate ?? false;
        const request = new QuickWindowRequest({
            workspaceId: adopted.workspaceId,
            windowId: adopted.windowId,
            spaceId: adopted.spaceId,
            isPrivate,
            pageId: adopted.pageId,
            input: adopted.url,
        });
        // An ambiguous reply may still have opened the frame. Only the
        // destination claims the page, and the core expires offers it never sees.
        if (shell && !this.session.closing.current) await request.open(shell).catch(() => false);
    }

    // #endregion
}

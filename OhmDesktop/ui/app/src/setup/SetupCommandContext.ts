import { type CommandContext, InterfaceLayoutDirection } from "@ohm/contracts";

import type { Session } from "../Session";
import type { MenuCommandContext } from "../shell/ContextMenu/CoreMenuPresenter";

/**
 * What a menu choice made in Setup is sent with: the window Setup shows over.
 * Setup shows no page and keeps no sidebar selection, and it reads left to
 * right, as the browser window's own context (`WindowCommandContext`) would
 * say of a window with neither.
 */
export class SetupCommandContext implements MenuCommandContext {
    // #region Variables

    private readonly session: Session;

    // #endregion

    // #region Constructors

    public constructor(session: Session) {
        this.session = session;
    }

    // #endregion

    // #region Actions - Context

    public current(): CommandContext {
        return {
            windowId: this.session.windowId,
            pageId: null,
            layoutDirection: InterfaceLayoutDirection.leftToRight,
            pageFacts: null,
            selectionRevision: null,
        };
    }

    // #endregion
}

import { type CommandContext, InterfaceLayoutDirection } from "@ohm/contracts";

import type { Session } from "../../Session";
import type { MenuCommandContext } from "../ContextMenu/CoreMenuPresenter";
import type { WindowSidebar } from "./WindowSidebar.svelte";

/**
 * What a menu choice is sent with from a sidebar that stands in no window of
 * its own, as Getting Started's practice sidebar does: its window, and its
 * selection's revision. It shows no page, so it names none, and it reads
 * left to right. A browser window's sidebar is sent with the window's own
 * context (`WindowCommandContext`).
 */
export class SidebarCommandContext implements MenuCommandContext {
    // #region Variables

    private readonly session: Session;
    private readonly sidebar: WindowSidebar;

    // #endregion

    // #region Constructors

    public constructor(session: Session, sidebar: WindowSidebar) {
        this.session = session;
        this.sidebar = sidebar;
    }

    // #endregion

    // #region Actions - Context

    public current(): CommandContext {
        return {
            windowId: this.session.windowId,
            pageId: null,
            layoutDirection: InterfaceLayoutDirection.leftToRight,
            pageFacts: null,
            selectionRevision: this.sidebar.selection.revision,
        };
    }

    // #endregion
}

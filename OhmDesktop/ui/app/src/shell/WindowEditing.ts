import type { ShellEditCommand, ShellTransport } from "@ohm/core-client";

import type { WindowCommandContext } from "./WindowCommandContext";

/**
 * Where the Edit menu's commands act, as the Mac's Edit menu sends them to
 * what has the keyboard: the page the window's commands act on, when the
 * keyboard was in a page as the menu opened, which the shell edits as the
 * page's own keys would, or the field of the interface's own that had it.
 * The drawn menu takes the keyboard while it shows, so the window notes
 * where the keyboard was before it does.
 */
export class WindowEditing {
    // #region Variables

    private readonly shell: ShellTransport | null;
    private readonly context: WindowCommandContext;

    /** The page that had the keyboard as the menu opened, or null. */
    private page: string | null = null;

    /** The element of the interface that had the keyboard as the menu opened, or null. */
    private field: HTMLElement | null = null;

    // #endregion

    // #region Constructors

    public constructor(shell: ShellTransport | null, context: WindowCommandContext) {
        this.shell = shell;
        this.context = context;
    }

    // #endregion

    // #region Actions - Editing

    /**
     * Notes what has the keyboard now, before a menu takes it: a page, when
     * the interface doesn't have it or an embedded page's element does, and
     * otherwise the interface's element.
     */
    public remember(): void {
        const focused = document.activeElement instanceof HTMLElement ? document.activeElement : null;
        const inPage = !document.hasFocus() || focused instanceof HTMLEmbedElement;
        this.page = inPage ? this.context.current().pageId : null;
        this.field = inPage ? null : focused;
    }

    /** Runs `command` where the keyboard was as the menu opened. */
    public run(command: ShellEditCommand): void {
        if (this.page && this.shell) {
            void this.shell.editPage(command, this.page);
            return;
        }
        const field = this.field;
        if (!field?.isConnected) return;
        field.focus({ preventScroll: true });
        if (document.execCommand(command.documentCommand) || !command.pastes) return;
        void this.pasteFromShell(field);
    }

    /** Types the clipboard's text into `field`, which the interface may not read itself. */
    private async pasteFromShell(field: HTMLElement): Promise<void> {
        const text = await this.shell?.readClipboardText();
        if (!text || !field.isConnected) return;
        field.focus({ preventScroll: true });
        document.execCommand("insertText", false, text);
    }

    // #endregion
}

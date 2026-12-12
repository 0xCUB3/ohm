import { type ShellTransport, ShellWindowCommand } from "@ohm/core-client";

import { SpecialKey } from "../core/SpecialKey";
import { WindowFrameState } from "./WindowFrameState";

/** The page filling this frame and its notice, as in the Mac's OhmExclusiveAccessContext. */
export class PageFullscreen {
    // #region Variables

    private readonly shell: ShellTransport | null;

    public readonly title = "Full screen";
    public readonly instruction = "Press Esc to exit full screen";

    /** Whether the host has given a page the whole frame. */
    public get active(): boolean {
        return !!this.shell && !!WindowFrameState.frameOf(this.shell).fullscreenPageId;
    }

    /** The requesting origin, for as long as the host shows its disclosure. */
    public get origin(): string | undefined {
        return this.shell ? WindowFrameState.frameOf(this.shell).fullscreenOrigin : undefined;
    }

    // #endregion

    // #region Constructors

    public constructor(shell: ShellTransport | null) {
        this.shell = shell;
    }

    // #endregion

    // #region Actions - Presentation

    /** Whether this embed is the one filling its frame. */
    public static includes(shell: ShellTransport | null, pageId: string | null): boolean {
        return !!shell && !!pageId && WindowFrameState.frameOf(shell).fullscreenPageId === pageId;
    }

    /** Leaves the document's fullscreen when Escape reaches the interface. */
    public exitOnEscape(event: KeyboardEvent): boolean {
        if (!this.active || SpecialKey.pressedBy(event) !== SpecialKey.escape) return false;
        event.preventDefault();
        event.stopImmediatePropagation();
        void this.shell?.window(ShellWindowCommand.exitPageFullscreen.name);
        return true;
    }

    // #endregion
}

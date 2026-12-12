import {
    Navigate,
    type PaletteNativeOpenMove,
    type PaletteSpaceMove,
    PaletteSurface,
    type ShortcutCommand,
    ShortcutModifiers,
} from "@ohm/contracts";

import { type PaletteHost, PaletteInteraction } from "../palette/PaletteInteraction.svelte";
import { PaletteMorph } from "../palette/PaletteMorph.svelte";
import type { Session } from "../Session";
import { WindowClipboard } from "../WindowClipboard";
import type { QuickWindowModel } from "./QuickWindowModel.svelte";

/**
 * A Quick Window's palette, as the Mac's `BrowserQuickWindowPaletteDestination`:
 * its address opens it with the page's address, and what the person picks
 * loads in the window's own page (`PaletteSurface.detached`), which lists no
 * commands, Settings or other openings.
 */
export class QuickWindowPalette implements PaletteHost {
    // #region Variables

    private readonly window: QuickWindowModel;
    private readonly clipboard: WindowClipboard;

    /** The handoff the overlay grows out of the address field by. */
    public readonly morph: PaletteMorph;

    /** The palette over the window, or null while none shows. */
    public model = $state.raw<PaletteInteraction | null>(null);

    public get session(): Session {
        return this.window.session;
    }

    /** A Quick Window's picks open only in its page, so no keys choose another opening. */
    public get held(): ShortcutModifiers {
        return ShortcutModifiers.None;
    }

    // #endregion

    // #region Constructors

    public constructor(window: QuickWindowModel) {
        this.window = window;
        this.clipboard = new WindowClipboard(window.shell);
        this.morph = new PaletteMorph(window.session.appearance);
    }

    // #endregion

    // #region Actions - Opening

    /** Opens the palette on the page's address, or puts away the one that shows, as Open Location does. */
    public toggle(): void {
        if (this.model) {
            this.dismiss();
            return;
        }
        this.window.recordActivity();
        this.model = new PaletteInteraction(
            this,
            {
                windowId: this.session.windowId,
                spaceId: this.window.spaceId,
                tabId: null,
                pageId: this.window.pageId,
                surface: PaletteSurface.detached,
            },
            this.window.page?.live.url ?? "",
            true,
        );
    }

    // #endregion

    // #region Actions - Host

    /** Puts the palette away, giving the page the keyboard back. */
    public dismiss(): void {
        const model = this.model;
        if (!model) return;
        model.close();
        this.model = null;
        requestAnimationFrame(() => this.model === null && this.window.focusPage());
    }

    public dismissModel(model: PaletteInteraction): void {
        if (this.model === model) this.dismiss();
    }

    /** The palette speaks for the page it opened over, while the window still shows it. */
    public hasOrigin(model: PaletteInteraction): boolean {
        return this.model === model && model.origin.pageId === this.window.pageId;
    }

    public canAct(model: PaletteInteraction): boolean {
        return this.hasOrigin(model);
    }

    /** The detached palette lists no commands. */
    public runCommand(_command: ShortcutCommand): Promise<boolean> {
        return Promise.resolve(false);
    }

    /** The detached palette lists no Settings. */
    public openSettings(): boolean {
        return false;
    }

    public copy(text: string): void {
        this.clipboard.copyText(text);
    }

    /** The detached palette lists no Spaces. */
    public showSpace(_move: PaletteSpaceMove): Promise<boolean> {
        return Promise.resolve(false);
    }

    /** Loads the pick in the window's page, the detached palette's one destination. */
    public async openNatively(move: PaletteNativeOpenMove): Promise<boolean> {
        const pageId = this.window.pageId;
        if (!pageId) return false;
        this.window.recordActivity();
        return this.session.core.sendQuietly(Navigate({ pageId, input: move.address })).catch(() => false);
    }

    // #endregion
}

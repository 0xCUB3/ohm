import {
    type CommandPageFacts,
    type Intent,
    NumberedSelectionTarget,
    PerformCommand,
    PerformSiteControlAction,
    ShortcutCommand,
    type SiteControlAction,
} from "@ohm/contracts";
import { CoreRejection } from "@ohm/core-client";

import { ShortcutKeys } from "../core/ShortcutKeys";
import { WindowPalette } from "../palette/WindowPalette.svelte";
import type { Session } from "../Session";
import type { WindowSettings } from "../settings/WindowSettings";
import { SpacePager } from "../spaces/SpacePager";
import type { RecentTabHold } from "../switcher/RecentTabHold.svelte";
import type { WindowClipboard } from "../WindowClipboard";
import type { HeldModifiers } from "./HeldModifiers.svelte";
import { SidebarCommand } from "./Sidebar/SidebarCommand";
import type { WindowAppMenu } from "./WindowAppMenu.svelte";
import type { WindowCommandContext } from "./WindowCommandContext";
import type { WindowContents } from "./WindowContents.svelte";
import type { WindowPeek } from "./WindowPeek.svelte";

/**
 * Runs a window's commands, as the Mac's `BrowserCommandActions.perform`
 * does: a key, a palette row or a button sends the core one `PerformCommand`
 * with what the window shows, and the core decides whether the command runs,
 * commits what it changes and asks the window for what only the window can
 * do. The window keeps only what is its own and the core never sees: the
 * sidebar selection takes the keys it answers first, the held-key recent-tab
 * switcher takes its presses, Close puts away the palette or a Peek in front
 * before the tab, and any other command puts the palette away before it runs.
 */
export class WindowCommands {
    // #region Static Variables

    /** Each window's commands, by the session it is open over: each window is its own document. */
    private static readonly windows = new WeakMap<Session, WindowCommands>();

    // #endregion

    // #region Variables

    private readonly session: Session;
    public readonly context: WindowCommandContext;
    private readonly peek: WindowPeek;
    private readonly settings: WindowSettings;
    private readonly recentTabs: RecentTabHold;
    private readonly appMenu: WindowAppMenu;

    /** The window's command palette, which lists and runs these commands. */
    public readonly palette: WindowPalette;

    /** What the current page offers the core's command palette. */
    public get pageFacts(): CommandPageFacts | null {
        return this.context.current().pageFacts;
    }

    // #endregion

    // #region Constructors

    public constructor(
        session: Session,
        contents: WindowContents,
        context: WindowCommandContext,
        peek: WindowPeek,
        settings: WindowSettings,
        recentTabs: RecentTabHold,
        clipboard: WindowClipboard,
        modifiers: HeldModifiers,
        appMenu: WindowAppMenu,
    ) {
        this.session = session;
        this.appMenu = appMenu;
        this.context = context;
        this.peek = peek;
        this.settings = settings;
        this.recentTabs = recentTabs;
        this.palette = new WindowPalette(session, contents, settings, this, clipboard, modifiers);
        WindowCommands.windows.set(session, this);
    }

    // #endregion

    // #region Actions - Lookup

    /** The commands of the window open over `session`, once it has drawn. */
    public static of(session: Session): WindowCommands | undefined {
        return WindowCommands.windows.get(session);
    }

    // #endregion

    // #region Actions - Running

    /**
     * Runs `command`, pressed with `keys` when a key ran it. A slide a click
     * started asks for its Space as it lands; a command run before then asks
     * at once, and runs once the window shows that Space.
     */
    public run(command: ShortcutCommand, keys: ShortcutKeys | null = null): void {
        const shows = SpacePager.shared.commitNow();
        if (shows) {
            void shows.then(() => this.perform(command, keys, false));
            return;
        }
        void this.perform(command, keys, false);
    }

    /** Runs a picked command through the same owner and reports the core's acceptance. */
    public runFromPalette(command: ShortcutCommand): Promise<boolean> {
        return this.perform(command, null, true);
    }

    /** Runs a Site Controls action on the page the window's page commands act on. */
    public performSiteControl(action: SiteControlAction): void {
        void this.send(PerformSiteControlAction({ action, context: this.context.current(), target: null }));
    }

    /** Shows the shown Space's Settings, as Ctrl+, does. */
    public openSettings(): void {
        this.palette.dismiss();
        this.settings.open();
    }

    /** Opens the window's application menu, or closes it while it shows, as Alt alone does. */
    public showAppMenu(): void {
        this.palette.dismiss();
        this.appMenu.toggleFromKeyboard();
    }

    /** Closes the Peek shown over the tab, as Esc does while one shows. */
    public closePeek(): void {
        this.peek.closeFromKeyboard();
    }

    private async perform(command: ShortcutCommand, keys: ShortcutKeys | null, fromPalette: boolean): Promise<boolean> {
        if (!window.dispatchEvent(new SidebarCommand(command, this.selectionKey(command)))) return false;
        if (this.recentTabs.press(command, keys)) {
            this.palette.dismiss();
            return false;
        }
        if (this.putsAwayWhatIsInFront(command, fromPalette)) return false;
        if (!fromPalette && !command.managesPalette) this.palette.dismiss();
        const spaceBefore = this.session.state.windows.get(this.session.windowId)?.shownSpaceId;
        const pager = SpacePager.shared;
        const destination = command.spaceDirection ? pager.noteStep(command.spaceDirection) : null;
        if (destination) pager.lead(destination);
        const accepted = await this.send(PerformCommand({ command, context: this.context.current() }));
        if (!accepted && destination) pager.abandon(destination);
        const spaceAfter = this.session.state.windows.get(this.session.windowId)?.shownSpaceId;
        if (accepted && keys && spaceAfter && spaceAfter !== spaceBefore && this.isSpaceShortcut(command))
            this.context.revealSidebarForSpaceShortcut();
        return accepted;
    }

    private isSpaceShortcut(command: ShortcutCommand): boolean {
        return command.selects === NumberedSelectionTarget.space || command.spaceDirection !== null;
    }

    /**
     * Close puts away what stands in front of the tab first, as the Mac's
     * closeTabOrWindow does: an open palette, then a Peek over the tab. Neither
     * is the core's, so the core's rule for the tab comes after.
     */
    private putsAwayWhatIsInFront(command: ShortcutCommand, fromPalette: boolean): boolean {
        if (command !== ShortcutCommand.closeTabOrWindow) return false;
        if (!fromPalette && this.palette.isOpen) {
            this.palette.dismiss();
            return true;
        }
        return this.peek.closeFromKeyboard();
    }

    /** The keys `command` is bound to, which the sidebar selection answers before any command. */
    private selectionKey(
        command: ShortcutCommand,
    ): { code: number; control: boolean; shift: boolean; alt: boolean } | null {
        const bound = this.session.core.state.shortcuts?.bindings.find((binding) => binding.command === command)?.keys;
        const keys = bound ? new ShortcutKeys(bound) : null;
        if (!keys || keys.code === null) return null;
        return { code: keys.code, control: keys.control, shift: keys.shift, alt: keys.alt };
    }

    private async send(intent: Intent): Promise<boolean> {
        try {
            await this.session.core.send(intent);
            return true;
        } catch (error: unknown) {
            if (!(error instanceof CoreRejection)) console.error(error);
            return false;
        }
    }

    // #endregion
}

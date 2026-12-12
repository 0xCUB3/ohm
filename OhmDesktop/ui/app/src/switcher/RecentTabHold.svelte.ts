import type { ShortcutCommand } from "@ohm/contracts";

import { KeyboardKey } from "../core/KeyboardKey";
import type { ShortcutKeys } from "../core/ShortcutKeys";
import { SpecialKey } from "../core/SpecialKey";
import type { Session } from "../Session";
import { ShownPage } from "../shell/ShownPage";

// #region Types

/** The modifiers the switcher's keys hold, whose release picks the highlighted tab. */
export interface SwitcherHold {
    readonly control: boolean;
    readonly shift: boolean;
    readonly alt: boolean;
}

/**
 * How a switcher began, which the window keeps from the first press on: the
 * window takes the keyboard for it at once, before the switcher draws, so a
 * quick release still arrives, and notes here what came before the switcher
 * could hear it.
 */
export interface SwitcherStart {
    /** The step the first press took. */
    readonly direction: 1 | -1;
    readonly hold: SwitcherHold;
    /** Further steps taken before the switcher drew. */
    steps: number;
    /** Whether the held keys were let go before the switcher drew. */
    released: boolean;
    /** Whether the keyboard went elsewhere before the switcher drew. */
    lost: boolean;
}

/** What the window passes on to a switcher while it is held. */
export interface SwitcherControls {
    /** Another press of the keys that opened it, or the other direction's, that the window heard. */
    step(direction: 1 | -1): void;
    keyDown(event: KeyboardEvent): void;
    keyUp(event: KeyboardEvent): void;
    /** The keyboard went elsewhere: a click away, or the window going to the background. */
    lostKeys(): void;
}

/** A switcher the window shows while it is held, and the press that began it. */
export interface HeldSwitcher {
    readonly start: SwitcherStart;
    readonly key: number;
}

// #endregion

/**
 * The recent-tab switcher while the keys of Most Recent Tab are held, as the
 * Mac's shows it where the person shows recent tabs while switching and the
 * keys hold a modifier. The switcher is the window's own: the command
 * carries which way it steps, the window takes the keyboard for it on the
 * first press, before it draws, so a quick release still arrives, and the
 * switcher shows the tab picked once the keys are let go. Keys that hold no
 * modifier, or a person who keeps the switcher off, run the command itself.
 */
export class RecentTabHold {
    // #region Variables

    private readonly session: Session;
    private start: SwitcherStart | null = null;
    private controls: SwitcherControls | null = null;

    /** The switcher the window shows while its keys are held, or null. */
    public held = $state.raw<HeldSwitcher | null>(null);

    /** Where the keyboard goes while the switcher is held, from the first press on. */
    public keys = $state<HTMLDivElement | undefined>();

    /** Whether a switcher began, drawn or not, so the window leaves its keys alone. */
    public get isHolding(): boolean {
        return this.start !== null;
    }

    // #endregion

    // #region Constructors

    public constructor(session: Session) {
        this.session = session;
    }

    // #endregion

    // #region Actions - Holding

    /**
     * Steps through recent tabs for `command`, pressed with `keys`: the
     * switcher takes another step while it is held, and opens when the keys
     * hold a modifier and the person shows recent tabs. Answers whether it
     * took the press, which otherwise runs the command.
     */
    public press(command: ShortcutCommand, keys: ShortcutKeys | null): boolean {
        const direction = command.recentTabDirection;
        if (!direction) return false;
        const step = direction.step < 0 ? -1 : 1;
        if (this.controls) {
            this.controls.step(step);
            return true;
        }
        if (this.start) {
            this.start.steps += step;
            return true;
        }
        if (!keys?.holdsModifier || !this.showsRecentTabs()) return false;
        const start: SwitcherStart = {
            direction: step,
            hold: { control: keys.control, shift: keys.shift, alt: keys.alt },
            steps: 0,
            released: false,
            lost: false,
        };
        this.start = start;
        this.keys?.focus();
        this.held = { start, key: Date.now() };
        return true;
    }

    /** The switcher drew, and takes what the window hears from here. */
    public register(controls: SwitcherControls | null): void {
        this.controls = controls;
    }

    /** The switcher ended, and the keyboard goes back to the page. */
    public end(): void {
        this.start = null;
        this.controls = null;
        this.held = null;
        requestAnimationFrame(() => ShownPage.focus());
    }

    private showsRecentTabs(): boolean {
        return this.session.core.state.workspaces.get(this.session.workspaceId)?.appPreferences.showsRecentTabs ?? true;
    }

    // #endregion

    // #region Actions - Keys

    /** A key pressed where the keyboard waits for the switcher: Tab steps until it draws. */
    public keyDown(event: KeyboardEvent): void {
        const start = this.start;
        if (!start) return;
        event.preventDefault();
        event.stopPropagation();
        if (this.controls) {
            this.controls.keyDown(event);
            return;
        }
        if (SpecialKey.tab.matches(event)) start.steps += event.shiftKey ? -1 : 1;
    }

    /** A key let go anywhere the interface has the keyboard: letting go of the held modifier picks the tab. */
    public keyUp(event: KeyboardEvent): void {
        const start = this.start;
        if (!start) return;
        if (this.controls) {
            this.controls.keyUp(event);
            return;
        }
        if (RecentTabHold.releases(event, start.hold)) start.released = true;
    }

    /** Whether a key coming up is one of the modifiers `hold` holds. */
    public static releases(event: { readonly key: string }, hold: SwitcherHold): boolean {
        return (
            (KeyboardKey.control.matches(event) && hold.control) ||
            (KeyboardKey.shift.matches(event) && hold.shift) ||
            (KeyboardKey.alt.matches(event) && hold.alt)
        );
    }

    /** The keyboard went elsewhere: a click away, or the window going to the background. */
    public lostKeys(): void {
        const start = this.start;
        if (!start) return;
        if (this.controls) this.controls.lostKeys();
        else start.lost = true;
    }

    // #endregion
}

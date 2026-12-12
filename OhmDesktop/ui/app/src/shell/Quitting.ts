import { AppPreferencesOf } from "@ohm/contracts";
import { CoreFailure, CoreStatus } from "@ohm/core-client";

import type { Session } from "../Session";
import { WindowPrompts } from "./prompts/WindowPrompts.svelte";
import { QuitPreparation } from "./QuitPreparation";

/**
 * Quitting Ohm from a window, as the Mac's `BrowserMacQuit` quits for the
 * person, from the application menu's Quit Ohm or by closing the last
 * browser window, which quits Ohm on Windows; a closing window holds its
 * close while it asks: "Quit Ohm?" first where the person
 * chose to be asked (Ask before quitting), then the core prepares the quit,
 * whose pages and downloads in progress may ask too. Once the core allows
 * it, every window closes and remembers itself for the next launch; else
 * this one stays, and Ohm with it. Quits the system or an update asks for
 * never ask the person.
 */
export class Quitting {
    // #region Static Variables

    /** Each window's quitting, by the session it is open over. */
    private static readonly windows = new WeakMap<Session, Quitting>();

    /** How often a held close is held again while the window asks; the shell gives each hold a minute. */
    private static readonly holdInterval = 20_000;

    // #endregion

    // #region Variables

    private readonly session: Session;

    /** Whether a quit is being asked about or prepared, so a second close asks nothing more meanwhile. */
    private underway = false;

    // #endregion

    // #region Constructors

    private constructor(session: Session) {
        this.session = session;
    }

    // #endregion

    // #region Actions - Lookup

    /** The quitting of the window open over `session`. */
    public static of(session: Session): Quitting {
        const known = Quitting.windows.get(session);
        if (known) return known;
        const quitting = new Quitting(session);
        Quitting.windows.set(session, quitting);
        return quitting;
    }

    // #endregion

    // #region Actions - Quitting

    /**
     * The person closed the last browser window, which quits Ohm: the close
     * waits while the person and the core decide, then every window closes
     * with the others, or this one stays open.
     */
    public async closeLastWindow(): Promise<void> {
        const shell = this.session.shell;
        if (!shell) return;
        // The shell has a close to hold only after the native close arrives.
        try {
            const held = await shell.holdClose();
            if (held.status !== CoreStatus.ok) throw new CoreFailure(held.status, "Holding the closing window");
        } catch (error) {
            await shell.cancelClose().catch(() => undefined);
            throw error;
        }
        await this.quit();
    }

    /**
     * The person chose Quit Ohm from the application menu, as the Mac's
     * Quit Ohm: the window asks as closing the last window does, then every
     * window closes with the others, or all of them stay.
     */
    public async quit(): Promise<void> {
        const shell = this.session.shell;
        if (!shell || this.underway) return;
        this.underway = true;
        const holding = setInterval(() => void shell.holdClose().catch(() => undefined), Quitting.holdInterval);
        let quitSent = false;
        try {
            if (await this.ask()) {
                const reply = await shell.quit();
                if (reply.status !== CoreStatus.ok) throw new CoreFailure(reply.status, "Quitting Ohm");
                quitSent = true;
            }
        } finally {
            clearInterval(holding);
            try {
                if (!quitSent) await shell.cancelClose();
            } finally {
                this.underway = false;
            }
        }
    }

    /** Asks the person where they chose to be asked, then the core; answers whether Ohm may quit. */
    private async ask(): Promise<boolean> {
        const questions = WindowPrompts.of(this.session)?.quitting;
        if (!questions) return false;
        if ((await this.confirms()) && !(await questions.confirm())) return false;
        return QuitPreparation.prepare(this.session, questions);
    }

    /**
     * Whether the person chose to be asked before quitting (Ask before
     * quitting), as the core reads it for this window's workspace: the
     * private window's keeps no app preferences of its own and follows the
     * person's own, which its read model doesn't hold.
     */
    private async confirms(): Promise<boolean> {
        const { core, workspaceId } = this.session;
        const preferences = await core.query(AppPreferencesOf({ workspaceId })).catch(() => null);
        return preferences?.confirmsQuit ?? true;
    }

    // #endregion
}

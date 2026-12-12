import { WorkspaceKind } from "@ohm/contracts";
import { ShellWindowKind } from "@ohm/core-client";

import { ExternalOpening } from "./ExternalOpening";
import { HandedAddresses } from "./HandedAddresses";
import type { Session } from "./Session";
import type { WindowClosing } from "./WindowClosing";

// #region Types

/** What tells a window's role apart, beside the shell's kind it plays. */
interface WindowRoleTraits {
    /** The workspace the window browses. */
    readonly workspaceKind: WorkspaceKind;
    /** Whether the window is one of the core's windows, which opens with the workspace. */
    readonly opensCoreWindow: boolean;
    /** Whether the core saves the window for the next launch, as it does every browser window inside Ohm. */
    readonly savesWindow: boolean;
    readonly borrowsSpace?: boolean;
    /** Whether the window opens on a Start Page, as the Mac's private window does. */
    readonly startsOnStartPage: boolean;
    /** Has the window hear its close as its role ends it. */
    readonly hearsClose: (closing: WindowClosing) => void;
    /** Starts the window opening what is handed to it from outside; answers the call that stops it. */
    readonly hearsOpens: (session: Session) => () => void;
}

// #endregion

/**
 * What a desktop window does as the kind of window the shell opened
 * (`ShellWindowKind`), as the Mac's `BrowserMacWindowKind` decides what each
 * of its windows holds: a browser window over the person's own Spaces, the
 * one private window over a private workspace of its own, or a Quick Window,
 * which shows one page of a Space beside a browser window and is no window
 * of the core's.
 */
export class WindowRole {
    // #region Static Variables

    /**
     * A browser window, which the core saves for the next launch, which
     * closes through the core, and which opens what other apps hand Ohm.
     */
    public static readonly browser = new WindowRole(ShellWindowKind.browser, {
        workspaceKind: WorkspaceKind.persistent,
        opensCoreWindow: true,
        savesWindow: true,
        startsOnStartPage: false,
        hearsClose: (closing) => closing.throughCore(),
        hearsOpens: (session) => ExternalOpening.hear(session),
    });

    /**
     * The private window, which browses a private workspace that starts
     * afresh each time it opens and is never saved; it opens on a Start Page,
     * takes the addresses Open Page in Private Window hands it, and closing it
     * ends private browsing.
     */
    public static readonly private = new WindowRole(ShellWindowKind.private, {
        workspaceKind: WorkspaceKind.private,
        opensCoreWindow: true,
        savesWindow: false,
        startsOnStartPage: true,
        hearsClose: (closing) => closing.endingPrivateBrowsing(),
        hearsOpens: (session) => HandedAddresses.hear(session),
    });

    /**
     * A Quick Window, which reads the person's own Spaces and opens no window
     * of the core's: its page opens beside the browser window it came from,
     * and it hears its own close (`QuickWindowModel`).
     */
    public static readonly quick = new WindowRole(ShellWindowKind.quick, {
        workspaceKind: WorkspaceKind.persistent,
        opensCoreWindow: false,
        savesWindow: false,
        startsOnStartPage: false,
        hearsClose: () => undefined,
        hearsOpens: () => (): void => {},
    });

    /** A browser window with a disposable workspace, as the Mac's temporary window. */
    public static readonly blank = new WindowRole(ShellWindowKind.blank, {
        workspaceKind: WorkspaceKind.persistent,
        opensCoreWindow: true,
        savesWindow: false,
        borrowsSpace: true,
        startsOnStartPage: false,
        hearsClose: (closing) => closing.endingBorrowedWorkspace(),
        hearsOpens: () => (): void => {},
    });

    /** Every role a desktop window plays. */
    public static readonly all: readonly WindowRole[] = [
        WindowRole.browser,
        WindowRole.private,
        WindowRole.quick,
        WindowRole.blank,
    ];

    // #endregion

    // #region Variables

    /** The shell's kind of window this role plays. */
    public readonly kind: ShellWindowKind;

    private readonly traits: WindowRoleTraits;

    /** The workspace the window browses. */
    public get workspaceKind(): WorkspaceKind {
        return this.traits.workspaceKind;
    }

    /** Whether the window is one of the core's windows, which it opens with the workspace. */
    public get opensCoreWindow(): boolean {
        return this.traits.opensCoreWindow;
    }

    /** Whether the core saves the window for the next launch. */
    public get savesWindow(): boolean {
        return this.traits.savesWindow;
    }

    /** Whether the window opens over a borrowed Space. */
    public get borrowsSpace(): boolean {
        return this.traits.borrowsSpace ?? false;
    }

    /** Whether the window opens on a Start Page. */
    public get startsOnStartPage(): boolean {
        return this.traits.startsOnStartPage;
    }

    /**
     * Whether the window is in the window stack the core sees, and so may be
     * the launch's window, which downloads the filter lists and checks for
     * updates.
     */
    public get isInWindowStack(): boolean {
        return this.kind.isInWindowStack;
    }

    // #endregion

    // #region Constructors

    private constructor(kind: ShellWindowKind, traits: WindowRoleTraits) {
        this.kind = kind;
        this.traits = traits;
    }

    // #endregion

    // #region Actions - Lookup

    /** The role a window of `kind` plays. */
    public static of(kind: ShellWindowKind): WindowRole {
        return WindowRole.all.find((role) => role.kind === kind) ?? WindowRole.browser;
    }

    // #endregion

    // #region Actions - Window

    /** Has the window hear its close as its role ends it. */
    public hearClose(closing: WindowClosing): void {
        this.traits.hearsClose(closing);
    }

    /** Starts `session`'s window opening what is handed to it from outside; answers the call that stops it. */
    public hearOpens(session: Session): () => void {
        return this.traits.hearsOpens(session);
    }

    // #endregion
}

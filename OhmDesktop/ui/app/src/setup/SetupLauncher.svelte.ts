import type { SetupEntry } from "@ohm/contracts";

// #region Types

/** Setup as it shows over the window: the setup it runs, whether it holds the launch back, and whether it is handing over. */
export interface ShownSetup {
    readonly entry: SetupEntry;
    readonly held: boolean;
    readonly handingOver: boolean;
}

// #endregion

/**
 * Ohm Setup over the window, as the Mac shows its setup window: a launch
 * held for first-run Setup shows it until it finishes, then the window opens
 * beneath it and Setup fades into it; Settings opens it over the window that
 * is already open. Each window is its own document, so the document keeps one.
 */
export class SetupLauncher {
    // #region Static Variables

    public static readonly shared = new SetupLauncher();

    // #endregion

    // #region Variables

    /** The Setup showing over the window, or null. */
    public shown = $state<ShownSetup | null>(null);

    // #endregion

    // #region Constructors

    private constructor() {}

    // #endregion

    // #region Actions - Showing

    /** Opens `entry` over the window, unless Setup already shows. */
    public open(entry: SetupEntry): void {
        this.shown ??= { entry, held: false, handingOver: false };
    }

    /** Shows the Setup a launch held its windows back for, or none. */
    public holdLaunch(entry: SetupEntry | null): void {
        this.shown = entry ? { entry, held: true, handingOver: false } : null;
    }

    /** Setup opened the window beneath it, and fades into it. */
    public handOver(presentation: ShownSetup | null): void {
        if (presentation && this.shown === presentation) this.shown = { ...presentation, handingOver: true };
    }

    public close(): void {
        this.shown = null;
    }

    // #endregion
}

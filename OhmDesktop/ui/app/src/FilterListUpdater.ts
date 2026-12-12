import type { FilterLists } from "@ohm/contracts";
import type { OhmKernel, ShellTransport } from "@ohm/core-client";

/**
 * Asks the native host to check for filter list updates at the same times as
 * the Mac's BrowserFilterListUpdater. The host fetches and reports each list
 * directly to the core and tells the interface when the check finishes.
 */
export class FilterListUpdater {
    // #region Static Variables

    /** How often the updater asks the core what is due while Ohm runs. */
    private static readonly interval = 60 * 60 * 1000;

    /** This window's updater, once its session has started one. */
    private static running: FilterListUpdater | null = null;

    /** This window's updater, once its session has started one. */
    public static get current(): FilterListUpdater | null {
        return FilterListUpdater.running;
    }

    // #endregion

    // #region Variables

    private readonly core: OhmKernel;
    private readonly shell: ShellTransport;
    private checking: Promise<void> | null;
    /** Whether a check came in while one ran. */
    private checksAgain: boolean;
    private timer: ReturnType<typeof setInterval> | null;
    private unsubscribe: (() => void) | null;
    /** The lists and the Super Copy switch the last check followed, so a change a download made asks for nothing more. */
    private lists: FilterLists | null;
    private cleans: boolean | undefined;

    // #endregion

    // #region Constructors

    private constructor(core: OhmKernel, shell: ShellTransport) {
        this.core = core;
        this.shell = shell;
        this.checking = null;
        this.checksAgain = false;
        this.timer = null;
        this.unsubscribe = null;
        this.lists = null;
        this.cleans = undefined;
    }

    // #endregion

    // #region Actions - Running

    /** Starts this window's updater for `core` over `shell`, stopping any it ran before. */
    public static start(core: OhmKernel, shell: ShellTransport): FilterListUpdater {
        FilterListUpdater.running?.stop();
        const updater = new FilterListUpdater(core, shell);
        FilterListUpdater.running = updater;
        updater.start();
        return updater;
    }

    /** Checks now, then every hour and whenever the lists or Super Copy change, until `stop`. */
    public start(): void {
        if (this.unsubscribe) return;
        this.timer = setInterval(() => void this.check(), FilterListUpdater.interval);
        this.lists = this.core.state.filterLists;
        this.cleans = this.core.state.links?.cleansCopiedLinks;
        // The core answers only what is due, so a change a download made asks for nothing more.
        this.unsubscribe = this.core.state.subscribe(() => this.published());
        void this.check();
    }

    /** Stops checking. */
    public stop(): void {
        if (this.timer !== null) clearInterval(this.timer);
        this.unsubscribe?.();
        this.timer = null;
        this.unsubscribe = null;
    }

    /** Checks again when a batch the core published changed the lists or Super Copy. */
    private published(): void {
        const state = this.core.state;
        if (state.filterLists === this.lists && state.links?.cleansCopiedLinks === this.cleans) return;
        this.lists = state.filterLists;
        this.cleans = state.links?.cleansCopiedLinks;
        void this.check();
    }

    // #endregion

    // #region Actions - Downloading

    /** Downloads each list due now, one at a time, and asks again when a check came in meanwhile. */
    public check(): Promise<void> {
        if (this.checking) {
            this.checksAgain = true;
            return this.checking;
        }
        this.checking = this.downloadDue();
        return this.checking;
    }

    /** Downloads what is due, then what came due during it, until a pass ends with no check waiting. */
    private async downloadDue(): Promise<void> {
        try {
            do {
                this.checksAgain = false;
                await this.shell.checkFilterLists();
            } while (this.checksAgain);
        } finally {
            this.checking = null;
        }
    }

    // #endregion
}

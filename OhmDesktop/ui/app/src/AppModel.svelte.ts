import { MediaQuery } from "svelte/reactivity";

import { BrowserBoot } from "./BrowserBoot";
import { type SessionLaunch, SessionRecoveryModel } from "./recovery/SessionRecoveryModel.svelte";
import { SessionStartupFailure } from "./recovery/SessionStartupFailure";
import type { Session } from "./Session";
import { SetupLauncher } from "./setup/SetupLauncher.svelte";
import { MenuLayer } from "./shell/ContextMenu/MenuLayer.svelte";
import { WindowTaskbar } from "./shell/WindowTaskbar.svelte";

/**
 * The document's window from its start: the session it boots over the core's
 * bridge, or why it could not, the Setup a held launch shows over it, the
 * window's one menu layer, and the appearance the document wears, the
 * session's once it has one and the system's before.
 */
export class AppModel implements SessionLaunch {
    // #region Static Variables

    /** The bridge a development window boots over when its address names none. */
    private static readonly defaultBridge = "ws://127.0.0.1:8787/core";

    // #endregion

    // #region Variables

    private readonly systemDark: MediaQuery;

    /** The bridge the window boots over. */
    private readonly bridge: string;

    /**
     * The session once the window has booted. Raw: the session's cells
     * (`closing`, `setup`) are shared with boot code that writes them directly,
     * so a deep proxy would hand the window copies that never see those writes.
     */
    public session: Session | null;

    /** Why the window could not boot, once it could not. */
    public failure: string | null;

    /** What a launch whose core couldn't open its session offers, while it shows. */
    public recovery: SessionRecoveryModel | null;

    /**
     * Setup over the window: a launch held for first-run Setup shows it until
     * it finishes, then the window opens beneath it and Setup fades into it;
     * Settings opens it over the window that is already open.
     */
    public readonly launcher: SetupLauncher;

    /** The window's menus, over Setup while it shows as over the browser window, which every part of either opens on. */
    public readonly menuLayer: MenuLayer;

    /** Whether the browser window shows: always, except under a Setup that holds the launch back and is not handing over. */
    public readonly showsBrowserWindow: boolean;

    // #endregion

    // #region Constructors

    /** Boots the window over the bridge its address names, and keeps the document's appearance. Make it during the app's initialization. */
    public constructor() {
        this.systemDark = new MediaQuery("(prefers-color-scheme: dark)");
        this.session = $state.raw<Session | null>(null);
        this.failure = $state<string | null>(null);
        this.recovery = $state.raw<SessionRecoveryModel | null>(null);
        this.launcher = SetupLauncher.shared;
        this.menuLayer = new MenuLayer();
        this.showsBrowserWindow = $derived(!(this.launcher.shown?.held && !this.launcher.shown.handingOver));
        $effect.pre(() => this.wearAppearance());
        $effect(() => {
            if (this.session?.platform.supportsTaskbarIntegration && this.session.shell) {
                new WindowTaskbar(this.session);
            }
        });
        this.bridge = new URLSearchParams(location.search).get("bridge") ?? AppModel.defaultBridge;
        this.boot();
    }

    // #endregion

    // #region Actions - Booting

    /** Tries the launch again, after the person dealt with what kept the session closed. */
    public retry(): void {
        this.boot();
    }

    private boot(): void {
        new BrowserBoot(this.bridge).start().then(
            (started) => this.started(started),
            (error: unknown) => this.failed(error),
        );
    }

    /** Takes the booted session, showing the Setup its launch holds for. */
    private started(session: Session | null): void {
        if (!session) return;
        // Development builds expose the session for inspection from the console.
        if (import.meta.env.DEV) Object.assign(window, { ohm: session });
        this.launcher.holdLaunch(session.setup.current?.entry ?? null);
        this.recovery = null;
        this.session = session;
        void session.catalogs.catch((error: unknown) => this.failed(error));
    }

    private failed(error: unknown): void {
        if (error instanceof SessionStartupFailure) {
            this.recovery = new SessionRecoveryModel(error, this);
            return;
        }
        this.recovery = null;
        this.failure = String(error);
    }

    // #endregion

    // #region Actions - Appearance

    /** Marks the document light or dark, as the session reads its appearance, or the system before it has one. */
    private wearAppearance(): void {
        const session = this.session;
        document.documentElement.dataset.appearance = (session ? session.appearance.readsDark : this.systemDark.current)
            ? "dark"
            : "light";
    }

    // #endregion
}

import { createSubscriber } from "svelte/reactivity";

import {
    type DefaultBrowserDisplay,
    DefaultBrowserPresentation,
    DefaultBrowserReading,
    type DefaultBrowserRequest,
    type DefaultBrowserRequestVisitor,
    DevicePlatform,
    visitDefaultBrowserRequest,
} from "@ohm/contracts";
import type { OhmKernel, ShellTransport } from "@ohm/core-client";

import type { Session } from "../Session";

// #region Types

/** What the check reads from the shell: Windows' answer, and the way to its Settings. */
export type DefaultBrowserSystem = Pick<ShellTransport, "defaultBrowser" | "openDefaultApps">;

// #endregion

/**
 * BrowserDefaultBrowserController and BrowserDefaultBrowserSection's state,
 * as Windows offers them: what Windows says about Ohm as the browser that
 * opens links, checked when a row first shows it, again on request and when
 * the person comes back from Windows' Settings, and the way to make Ohm the
 * default while it would help. The core says what each reading shows and
 * which way, if any, it offers (`DefaultBrowserPresentation`); Windows lets
 * only the person choose, in its own Settings, as
 * BrowserDefaultBrowserRequestStyle.systemSettings does. A later check's
 * answer wins over an earlier one's.
 */
export class DefaultBrowserCheck implements DefaultBrowserRequestVisitor<void> {
    // #region Static Variables

    /** Check Again's handle for tests, as the Mac's button ships with it (BrowserDefaultBrowserSection.swift:92). */
    public static readonly checkAgainIdentifier = "check-default-browser-status";

    /** The status's style where its reading has no tone. */
    private static readonly quietTone = "quiet";

    // #endregion

    // #region Variables

    private readonly system: DefaultBrowserSystem | null;
    private readonly core: OhmKernel;
    private readonly track: () => void;
    private offers = $state.raw<ReadonlyMap<DefaultBrowserReading, DefaultBrowserDisplay>>(new Map());
    private latest = $state.raw<DefaultBrowserReading>(DefaultBrowserReading.unchecked);
    private checking = $state(true);
    private openedSettings: boolean;
    private generation: number;

    /** What Windows said last, or Not checked before it has. */
    public get reading(): DefaultBrowserReading {
        this.track();
        return this.latest;
    }

    /** The status's style: its reading's tone, or the row's quiet style. */
    public get tone(): string {
        return this.reading.tone?.name ?? DefaultBrowserCheck.quietTone;
    }

    /** Whether a check is out. */
    public get isChecking(): boolean {
        this.track();
        return this.checking;
    }

    /** The way to make Ohm the default the core offers for the reading, or null where none would help. */
    public get request(): DefaultBrowserRequest | null {
        return this.offers.get(this.reading)?.request ?? null;
    }

    /** Whether the way offered can do anything in this window, which has a shell to ask. */
    public get canRequest(): boolean {
        return this.system !== null;
    }

    /** Why the system could not say, once the check is done, which the row's group shows beneath it. */
    public get detail(): string | null {
        return this.isChecking ? null : this.reading.detail;
    }

    // #endregion

    // #region Constructors

    private constructor(system: DefaultBrowserSystem | null, core: OhmKernel) {
        this.system = system;
        this.core = core;
        this.openedSettings = false;
        this.generation = 0;
        // The first row that reads the check starts it, and follows the person's return from Settings until the last stops.
        this.track = createSubscriber(() => {
            const returned = (): void => this.returned();
            window.addEventListener("focus", returned);
            void this.refresh();
            return () => window.removeEventListener("focus", returned);
        });
        void this.askOffers();
    }

    // #endregion

    // #region Actions - Checking

    /** The check of `session`'s window, which asks its shell, or the stand-in for one a snapshot session asked for. */
    public static of(session: Session): DefaultBrowserCheck {
        return new DefaultBrowserCheck(session.shell ?? session.engine?.shellStandIn ?? null, session.core);
    }

    /** Asks Windows again, as Check Again does. A later check's answer wins over an earlier one's. */
    public async refresh(): Promise<void> {
        const generation = ++this.generation;
        this.checking = true;
        const state = this.system ? await this.system.defaultBrowser().catch(() => null) : null;
        if (generation !== this.generation) return;
        this.latest = DefaultBrowserReading.named(state) ?? DefaultBrowserReading.unavailable;
        this.checking = false;
    }

    /**
     * Asks the core, once, what each reading offers here
     * (`DefaultBrowserPresentation`), so a check's answer shows whole the
     * moment Windows gives it, without waiting on the core.
     */
    private async askOffers(): Promise<void> {
        const displays = await Promise.all(
            DefaultBrowserReading.all.map((reading) =>
                this.core.query(DefaultBrowserPresentation({ platform: DevicePlatform.windows, reading })),
            ),
        );
        this.offers = new Map(displays.map((display) => [display.reading, display]));
    }

    // The choice is made in Windows' Settings, another app; once the person
    // comes back from it, the row says what they chose.
    private returned(): void {
        if (!this.openedSettings) return;
        this.openedSettings = false;
        void this.refresh();
    }

    // #endregion

    // #region Actions - Requests

    /** Takes the way the row offers to make Ohm the default. */
    public requestDefault(): void {
        const request = this.request;
        if (request) visitDefaultBrowserRequest(request, this);
    }

    /** The system asks the person itself, which the core never offers on Windows. */
    public direct(): void {
        throw new Error("The core offered to make Ohm the default directly, which Windows lets no app do.");
    }

    /** Opens Windows' Default apps on Ohm's page, where the person makes the choice. */
    public systemSettings(): void {
        const system = this.system;
        if (!system) return;
        this.openedSettings = true;
        void system.openDefaultApps().then((opened) => {
            if (!opened) this.openedSettings = false;
        });
    }

    // #endregion
}

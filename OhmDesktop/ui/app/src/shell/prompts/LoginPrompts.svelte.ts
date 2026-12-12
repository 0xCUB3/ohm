import { SettingsDestination as PasswordsDestination } from "@ohm/contracts";
import type { ShellLoginOffer, ShellTransport } from "@ohm/core-client";

import type { Session } from "../../Session";
import { WindowSettings } from "../../settings/WindowSettings";
import { LoginPromptKey } from "./LoginPromptKey";

// #region Types

export interface PageLoginPrompt {
    readonly pageId: string;
    readonly zoom: number;
    readonly offer: ShellLoginOffer;
}

// #endregion

/** The redacted credential prompt for a window, as in the Mac's BrowserCredentialChrome. */
export class LoginPrompts {
    // #region Variables

    private readonly shell: ShellTransport | null;
    private readonly session: Session;
    public readonly offersSettings: boolean;
    private current = $state.raw<PageLoginPrompt | null>(null);
    private selection = $state(0);
    public readonly selectedHandle = $derived(this.current?.offer.choices[this.selection]?.handle ?? null);

    // #endregion

    // #region Constructors

    public constructor(session: Session) {
        const shell = session.shell;
        this.session = session;
        this.shell = shell;
        this.offersSettings = shell?.supportsPasswordManagement === true;
        if (shell) {
            shell.onLoginOffer = (pageId, zoom, offer) => this.show(pageId, zoom, offer);
            shell.onLoginKey = (action) => LoginPromptKey.named(action)?.act(this);
        }
    }

    // #endregion

    // #region Actions - Offers

    public forPage(pageId: string | null): PageLoginPrompt | null {
        const current = this.current;
        return current && !current.offer.reoffer && this.matchesPage(pageId) ? current : null;
    }

    public reofferForPage(pageId: string | null): ShellLoginOffer["reoffer"] {
        return this.matchesPage(pageId) ? (this.current?.offer.reoffer ?? null) : null;
    }

    private matchesPage(pageId: string | null): boolean {
        return pageId !== null && this.current?.pageId === pageId.toUpperCase();
    }

    public openSettings(): void {
        const settings = WindowSettings.of(this.session);
        this.dismiss();
        settings?.openPage(PasswordsDestination.passwords);
    }

    public openPaymentCards(): void {
        this.dismiss();
        WindowSettings.of(this.session)?.openPaymentCards();
    }

    public choose(handle: string): void {
        void this.shell?.answerLogin(handle).catch(() => false);
    }

    public chooseSelected(): void {
        if (this.selectedHandle) this.choose(this.selectedHandle);
    }

    public step(direction: number): void {
        const count = this.current?.offer.choices.length ?? 0;
        if (count) this.selection = (this.selection + direction + count) % count;
    }

    public dismiss(): void {
        this.current = null;
        void this.shell?.answerLogin(null).catch(() => false);
    }

    // #endregion

    // #region Mutators

    private show(pageId: string, zoom: number, offer: ShellLoginOffer | null): void {
        if (offer?.choices[0]?.handle !== this.current?.offer.choices[0]?.handle) this.selection = 0;
        this.current = offer ? { pageId, zoom, offer } : null;
    }

    // #endregion
}

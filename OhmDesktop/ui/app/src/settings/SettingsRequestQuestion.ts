import type { Intent, SettingsConfirmedCommit } from "@ohm/contracts";

import { WindowQuestion } from "../shell/questions/WindowQuestion";

// #region Types

/** What sends a request a Settings surface asked the core about once the person confirms it, and follows how it goes. */
export interface SettingsRequest {
    send(intent: Intent): void;
}

// #endregion

/**
 * The question the core answered for a request a Settings surface names
 * itself, such as Remove All on a Space's website data or Clear on its
 * browsing data (`SettingsConfirmedCommit`): the core's words on the window's
 * question sheet, and, once confirmed, its intent handed back to the surface
 * that asked, which sends it and says how it went.
 */
export class SettingsRequestQuestion extends WindowQuestion {
    // #region Variables

    private readonly request: SettingsRequest;
    private readonly intent: Intent;

    // #endregion

    // #region Constructors

    public constructor(commit: SettingsConfirmedCommit, request: SettingsRequest) {
        super(commit);
        this.request = request;
        this.intent = commit.intent;
    }

    // #endregion

    // #region Actions - Answers

    public confirm(): void {
        this.request.send(this.intent);
    }

    // #endregion
}

import type { AppConfiguration, Rejection } from "@ohm/contracts";
import { CoreRejection, type ShellTransport } from "@ohm/core-client";

import { StorageRefusal } from "./StorageRefusal";

/**
 * A launch whose core couldn't open its session file, as the Mac's
 * `BrowserSessionStartupFailure`: the shell that hosts the core, the
 * configuration that names the session's folder, and whether a newer Ohm
 * wrote the file, which a restore must not undo.
 */
export class SessionStartupFailure extends Error {
    // #region Static Variables

    private static readonly refusal = new StorageRefusal();

    // #endregion

    // #region Variables

    public readonly shell: ShellTransport;
    public readonly configuration: AppConfiguration;
    public readonly requiresNewerApp: boolean;

    // #endregion

    // #region Constructors

    private constructor(shell: ShellTransport, configuration: AppConfiguration, rejection: Rejection, newer: boolean) {
        super(rejection.$kind);
        this.shell = shell;
        this.configuration = configuration;
        this.requiresNewerApp = newer;
    }

    // #endregion

    // #region Actions - Recognizing

    /** The failure `error` describes, when it is the core's refusal to open its session; otherwise `error` itself. */
    public static of(error: unknown, shell: ShellTransport, configuration: AppConfiguration): unknown {
        if (!(error instanceof CoreRejection)) return error;
        const newer = SessionStartupFailure.refusal.respond(error.rejection);
        return newer === undefined ? error : new SessionStartupFailure(shell, configuration, error.rejection, newer);
    }

    // #endregion
}

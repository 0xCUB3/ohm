import { messageOfRejection, PromptLabel, TextFormat, WindowChromeLabel } from "@ohm/contracts";
import { CoreRejection, OhmKernel, type ShellTransport } from "@ohm/core-client";

import type { SessionStartupFailure } from "./SessionStartupFailure";

// #region Types

/** What tries the launch again once the person has dealt with what kept the session closed. */
export interface SessionLaunch {
    retry(): void;
}

// #endregion

/**
 * What a launch whose core couldn't open its session offers, as the Mac's
 * `BrowserSessionRecoveryView`: the session's files are kept and browsing
 * waits; a recovery checkpoint the host found can be restored in place of the
 * session file, after the person confirms, before trying again; and Show
 * Saved Files opens the folder that keeps them.
 */
export class SessionRecoveryModel {
    // #region Static Variables

    private static readonly textFormat = TextFormat.shared;
    private static readonly restoreTimeout = 30_000;
    private static readonly dates = new Intl.DateTimeFormat(undefined, { dateStyle: "medium", timeStyle: "short" });

    // #endregion

    // #region Variables

    private readonly failure: SessionStartupFailure;
    private readonly launch: SessionLaunch;

    /** When the recovery checkpoint was saved, once the host has said, or null when there is none. */
    private checkpoint = $state.raw<Date | null>(null);

    /** Why the last restore didn't happen, or null. */
    public recoveryError = $state<string | null>(null);

    /** Whether the person is asked to confirm restoring the checkpoint. */
    public confirmsRestore = $state(false);

    /** Whether a restore or retry is under way. */
    public working = $state(false);

    public readonly title = WindowChromeLabel.sessionNotOpened.text;
    public readonly message = WindowChromeLabel.sessionFilesPreserved.text;
    public readonly restoreTitle = WindowChromeLabel.restoreCheckpoint.text;
    public readonly retryTitle = WindowChromeLabel.retrySession.text;
    public readonly showFilesTitle = WindowChromeLabel.showSavedFiles.text;
    public readonly confirmTitle = WindowChromeLabel.restoreCheckpointQuestion.text;
    public readonly confirmMessage = WindowChromeLabel.restoreCheckpointWarning.text;
    public readonly cancelTitle = PromptLabel.cancel.text;

    /** The shell that hosts the window's controls. */
    public get shell(): ShellTransport {
        return this.failure.shell;
    }

    /** Whether a recovery checkpoint can be restored: one was found, and no newer Ohm wrote the session. */
    public get offersRestore(): boolean {
        return !this.failure.requiresNewerApp && this.checkpoint !== null;
    }

    /** What the view says about recovering: a newer Ohm wrote it, a checkpoint is available, or none is. */
    public get recoveryNote(): string {
        if (this.failure.requiresNewerApp) return WindowChromeLabel.sessionFromNewerApp.text;
        if (!this.checkpoint) return WindowChromeLabel.noRecoveryCheckpoint.text;
        return SessionRecoveryModel.textFormat.format(WindowChromeLabel.recoveryCheckpointAvailable.text, [
            SessionRecoveryModel.dates.format(this.checkpoint),
        ]);
    }

    // #endregion

    // #region Constructors

    /** Offers recovery from `failure`, trying `launch` again when asked. */
    public constructor(failure: SessionStartupFailure, launch: SessionLaunch) {
        this.failure = failure;
        this.launch = launch;
        if (!failure.requiresNewerApp) void this.readCheckpoint();
    }

    // #endregion

    // #region Actions - Recovering

    private async readCheckpoint(): Promise<void> {
        const recovery = await this.failure.shell.sessionRecovery().catch(() => null);
        this.checkpoint = recovery?.checkpoint ?? null;
    }

    public askToRestore(): void {
        if (!this.working && this.offersRestore) this.confirmsRestore = true;
    }

    public cancelRestore(): void {
        this.confirmsRestore = false;
    }

    /** Puts the checkpoint in place of the session file, then tries the launch again; a refusal says why. */
    public async restore(): Promise<void> {
        if (this.working || !this.confirmsRestore) return;
        this.confirmsRestore = false;
        this.recoveryError = null;
        this.working = true;
        try {
            await OhmKernel.restoreRecoveryCheckpoint(
                this.failure.shell,
                this.failure.configuration,
                AbortSignal.timeout(SessionRecoveryModel.restoreTimeout),
            );
        } catch (error: unknown) {
            this.working = false;
            this.recoveryError =
                (error instanceof CoreRejection ? messageOfRejection(error.rejection) : null) ??
                WindowChromeLabel.checkpointNotRestored.text;
            return;
        }
        this.launch.retry();
    }

    public retry(): void {
        if (this.working) return;
        this.recoveryError = null;
        this.working = true;
        this.launch.retry();
    }

    public showSavedFiles(): void {
        void this.failure.shell.showSavedFiles();
    }

    // #endregion
}

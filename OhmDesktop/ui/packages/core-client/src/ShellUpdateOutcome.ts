import type { CoreReply } from "./CoreTransport";
import { ReplyStatus } from "./ReplyStatus";
import type { ShellChannel } from "./ShellChannel";
import { ShellUpdateFailure, type ShellUpdateFailureReason } from "./ShellUpdateFailure";

// #region Types

/**
 * How an update's install went: the installer runs and Ohm quits for it,
 * or it didn't, because the download failed or arrived other than the feed
 * said, or the installer would not start.
 */
export type ShellUpdateInstall =
    { readonly result: "installing" } | { readonly result: "failed"; readonly reason: ShellUpdateFailureReason };

interface InstallUpdatePayload {
    readonly result?: string;
    readonly reason?: string;
}

// #endregion

/**
 * Decodes `DesktopBridge::InstallUpdate`'s reply into either an `installing`
 * result or a typed `failed` result with a validated `ShellUpdateFailureReason`.
 */
export class ShellUpdateOutcome {
    // #region Static Variables

    /** The installer started and Ohm is quitting for it. */
    public static readonly installing = new ShellUpdateOutcome("installing", () => ({ result: "installing" }));

    /** The update could not be downloaded, verified, or launched. */
    public static readonly failed = new ShellUpdateOutcome("failed", (reason) => ({
        result: "failed",
        reason: ShellUpdateFailure.named(reason),
    }));

    /** Every top-level update install outcome the shell reports. */
    public static readonly all: readonly ShellUpdateOutcome[] = [
        ShellUpdateOutcome.installing,
        ShellUpdateOutcome.failed,
    ];

    // #endregion

    // #region Variables

    /** The wire `result` string reported by `DesktopBridge::InstallUpdate`. */
    public readonly name: string;
    private readonly buildInstall: (reason: string | undefined) => ShellUpdateInstall;

    // #endregion

    // #region Constructors

    private constructor(name: string, buildInstall: (reason: string | undefined) => ShellUpdateInstall) {
        this.name = name;
        this.buildInstall = buildInstall;
    }

    // #endregion

    // #region Actions - Decoding

    /** Decodes `reply` from `"installUpdate"`, reporting `failed`/`unavailable` on non-OK status. */
    public static fromReply(reply: CoreReply, channel: ShellChannel): ShellUpdateInstall {
        if (!ReplyStatus.from(reply.status).isOk) return ShellUpdateOutcome.failed.toInstall(undefined);
        const answer = channel.decodeJson<InstallUpdatePayload>(reply.bytes);
        const matched =
            ShellUpdateOutcome.all.find((candidate) => candidate.name === answer.result) ?? ShellUpdateOutcome.failed;
        return matched.toInstall(answer.reason);
    }

    /** Builds the public `ShellUpdateInstall` value for this outcome and optional `reason`. */
    public toInstall(reason: string | undefined): ShellUpdateInstall {
        return this.buildInstall(reason);
    }

    // #endregion
}

import type { CoreReply } from "./CoreTransport";
import { ReplyStatus } from "./ReplyStatus";
import type { ShellChannel } from "./ShellChannel";

// #region Types

/**
 * How the last update's install went, as the launch after it found it. A
 * failed install names the version that started it, and the log Setup kept,
 * where it kept one.
 */
export interface ShellInstallReport {
    readonly result: ShellInstallResult;
    readonly fromVersion: string | null;
    readonly log: string | null;
}

interface UpdateReportPayload {
    readonly result?: string;
    readonly fromVersion?: string;
    readonly log?: string | null;
}

// #endregion

/**
 * What the last update's install came to (`DesktopBridge::UpdateReport`):
 * nothing was installed since, the update installed, or Setup ran and
 * failed, leaving the version that started it.
 */
export class ShellInstallResult {
    // #region Static Variables

    /** No update was installed since the last launch. */
    public static readonly none = new ShellInstallResult("none", false);

    /** The update installed. */
    public static readonly installed = new ShellInstallResult("installed", false);

    /** Setup ran and failed. */
    public static readonly failed = new ShellInstallResult("failed", true);

    /** Every result the shell reports. */
    public static readonly all: readonly ShellInstallResult[] = [
        ShellInstallResult.none,
        ShellInstallResult.installed,
        ShellInstallResult.failed,
    ];

    // #endregion

    // #region Variables

    /** The result's wire spelling. */
    public readonly name: string;

    /** Whether the report names the version that started the install and its log. */
    public readonly describesFailure: boolean;

    // #endregion

    // #region Constructors

    private constructor(name: string, describesFailure: boolean) {
        this.name = name;
        this.describesFailure = describesFailure;
    }

    // #endregion

    // #region Actions - Decoding

    /** Decodes `reply` from `"updateReport"`: none where Ohm isn't installed or the engine can't say. */
    public static fromReply(reply: CoreReply, channel: ShellChannel): ShellInstallReport {
        if (!ReplyStatus.from(reply.status).isOk) return ShellInstallResult.none.report({});
        const answer = channel.decodeJson<UpdateReportPayload>(reply.bytes);
        const result = ShellInstallResult.all.find((candidate) => candidate.name === answer.result);
        return (result ?? ShellInstallResult.none).report(answer);
    }

    private report(answer: UpdateReportPayload): ShellInstallReport {
        return {
            result: this,
            fromVersion: this.describesFailure ? (answer.fromVersion ?? "") : null,
            log: this.describesFailure ? (answer.log ?? null) : null,
        };
    }

    // #endregion
}

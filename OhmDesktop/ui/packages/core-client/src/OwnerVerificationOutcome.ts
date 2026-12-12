import type { CoreReply } from "./CoreTransport";
import type { ShellChannel } from "./ShellChannel";

// #region Types

/** How Windows Hello answered a request to verify the device's owner. */
export type OwnerVerification = (typeof OwnerVerificationOutcome.all)[number]["name"];

interface OwnerVerificationPayload {
    readonly result?: string;
}

// #endregion

/**
 * Decodes `DesktopBridge::VerifyOwner`'s reply into one of the four known
 * Windows Hello outcomes, treating unrecognized or unreadable payloads as
 * `unavailable`.
 */
export class OwnerVerificationOutcome<Name extends string = string> {
    // #region Static Variables

    public static readonly verified = new OwnerVerificationOutcome("verified");
    public static readonly canceled = new OwnerVerificationOutcome("canceled");
    public static readonly busy = new OwnerVerificationOutcome("busy");
    public static readonly unavailable = new OwnerVerificationOutcome("unavailable");

    /** Every owner-verification outcome the Windows shell reports. */
    public static readonly all = [
        OwnerVerificationOutcome.verified,
        OwnerVerificationOutcome.canceled,
        OwnerVerificationOutcome.busy,
        OwnerVerificationOutcome.unavailable,
    ] as const;

    // #endregion

    // #region Variables

    /** The wire result name returned by `DesktopBridge::AnswerOwner`. */
    public readonly name: Name;

    // #endregion

    // #region Constructors

    private constructor(name: Name) {
        this.name = name;
    }

    // #endregion

    // #region Actions - Decoding

    /** Decodes `reply` from `"verifyOwner"`, falling back to `unavailable` on any unknown or malformed reply. */
    public static fromReply(reply: CoreReply, channel: ShellChannel): OwnerVerification {
        try {
            const { result } = channel.decodeJson<OwnerVerificationPayload>(reply.bytes);
            return (
                OwnerVerificationOutcome.all.find((candidate) => candidate.name === result) ??
                OwnerVerificationOutcome.unavailable
            ).name;
        } catch {
            return OwnerVerificationOutcome.unavailable.name;
        }
    }

    // #endregion
}

import { SpaceAccessLabel } from "@ohm/contracts";
import type { OwnerVerification } from "@ohm/core-client";

/** Interprets the shell's verification reply at the authentication boundary. */
export class SpaceVerification {
    // #region Static Variables

    /** Device-owner verification granted access. */
    public static readonly verified = new SpaceVerification("verified", null);

    /** The verification prompt was cancelled. */
    public static readonly canceled = new SpaceVerification("canceled", SpaceAccessLabel.authenticationDenied);

    /** The verification service was already busy. */
    public static readonly busy = new SpaceVerification("busy", SpaceAccessLabel.authenticationDenied);

    /** The verification service could not complete. */
    public static readonly unavailable = new SpaceVerification(
        "unavailable",
        SpaceAccessLabel.authenticationUnavailable,
    );

    /** The outcomes the shell can report. */
    public static readonly all = [
        SpaceVerification.verified,
        SpaceVerification.canceled,
        SpaceVerification.busy,
        SpaceVerification.unavailable,
    ] as const;

    // #endregion

    // #region Variables

    /** The platform's spelling of this result. */
    public readonly name: OwnerVerification;

    /** The failure shown for this result, or null after verification. */
    public readonly failure: SpaceAccessLabel | null;

    /** Whether the platform verified the device owner. */
    public get authenticated(): boolean {
        return this.failure === null;
    }

    // #endregion

    // #region Constructors

    private constructor(name: OwnerVerification, failure: SpaceAccessLabel | null) {
        this.name = name;
        this.failure = failure;
    }

    // #endregion

    // #region Actions - Decoding

    /** Resolves the shell reply, with the unavailable outcome for an unrecognized reply. */
    public static named(name: OwnerVerification): SpaceVerification {
        return SpaceVerification.all.find((result) => result.name === name) ?? SpaceVerification.unavailable;
    }

    // #endregion
}

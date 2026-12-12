import { TextFormat, type UpdateChannel, type UpdateFailure, UpdateLabel, UpdateStep } from "@ohm/contracts";

import type { UpdateRelease } from "./Appcast";

/**
 * Where an installed Ohm for Windows' update stands, as the Mac's
 * BrowserSoftwareUpdateModel holds it: the core's step, which names it and
 * says what it offers, the release in hand while there is one, the line under
 * the step's title, and how much of a download has arrived.
 */
export class UpdatePhase {
    // #region Static Variables

    private static readonly textFormat = TextFormat.shared;

    /** The whole of a download, which `progress` is a fraction of. */
    public static readonly progressMaximum = 1;

    public static readonly idle = new UpdatePhase(UpdateStep.idle, null, null, 0, 0);
    public static readonly checking = new UpdatePhase(UpdateStep.checking, null, null, 0, 0);
    public static readonly upToDate = new UpdatePhase(UpdateStep.upToDate, null, null, 0, 0);

    // #endregion

    // #region Variables

    /** The core's step, with its title, what it shows and the commands it offers. */
    public readonly step: UpdateStep;

    /** The release the update is about, while it has one. */
    public readonly release: UpdateRelease | null;

    /** The channel that offered the release while the Install button is available. */
    public readonly offerChannel: UpdateChannel | null;

    /** The line under the step's title: the release's version, or why the update failed. */
    public readonly detail: string | null;

    private readonly received: number;
    private readonly total: number;

    /** How much of the release has arrived, from 0 to 1, while bytes move and their total is known. */
    public get progress(): number | null {
        return this.step.isTransferring && this.total > 0 ? Math.min(this.received / this.total, 1) : null;
    }

    /** Whether a release is downloading or installing, which a change of channel leaves to finish. */
    public get isInstalling(): boolean {
        return this.release !== null && this.step.isWorking;
    }

    /** Whether work under way shows as a spinner, where no measured progress shows it. */
    public get showsActivity(): boolean {
        return this.step.isWorking && this.progress === null;
    }

    // #endregion

    // #region Constructors

    private constructor(
        step: UpdateStep,
        release: UpdateRelease | null,
        detail: string | null,
        received: number,
        total: number,
        offerChannel: UpdateChannel | null = null,
    ) {
        this.step = step;
        this.release = release;
        this.detail = detail;
        this.received = received;
        this.total = total;
        this.offerChannel = offerChannel;
    }

    // #endregion

    // #region Actions - Phases

    /** The feed offers `release`. */
    public static available(release: UpdateRelease, channel: UpdateChannel): UpdatePhase {
        return UpdatePhase.with(UpdateStep.available, release, 0, release.length, channel);
    }

    /** `release` is downloading, none of it arrived yet. */
    public static downloading(release: UpdateRelease): UpdatePhase {
        return UpdatePhase.with(UpdateStep.downloading, release, 0, release.length);
    }

    /** `release` checked out and its installer runs. */
    public static installing(release: UpdateRelease): UpdatePhase {
        return UpdatePhase.with(UpdateStep.installing, release, 0, 0);
    }

    /** The check or install did not go through, for `failure`'s reason. */
    public static failed(failure: UpdateFailure): UpdatePhase {
        return new UpdatePhase(UpdateStep.failed, null, failure.message, 0, 0);
    }

    /** This phase with `received` of `total` bytes arrived, where bytes move in it. */
    public progressed(received: number, total: number): UpdatePhase {
        return this.step.isTransferring ? new UpdatePhase(this.step, this.release, this.detail, received, total) : this;
    }

    private static with(
        step: UpdateStep,
        release: UpdateRelease,
        received: number,
        total: number,
        offerChannel: UpdateChannel | null = null,
    ): UpdatePhase {
        const detail = UpdatePhase.textFormat.format(UpdateLabel.version.text, [release.version]);
        return new UpdatePhase(step, release, detail, received, total, offerChannel);
    }

    // #endregion
}

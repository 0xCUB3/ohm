import {
    ChooseUpdateCandidate,
    DevicePlatform,
    type SidebarWidgetUpdate,
    TextFormat,
    ToastNotice,
    UpdateChannel,
    UpdateChannels,
    type UpdateChannelSelection,
    UpdateCommand,
    UpdateFailure,
    UpdateIsNewer,
    UpdateLabel,
} from "@ohm/contracts";
import { CoreRejection, type OhmKernel, type ShellTransport, type ShellUpdateSettings } from "@ohm/core-client";

import type { Choice } from "../settings/controls";
import { WindowNotices } from "../WindowNotices";
import { Appcast, type UpdateRelease } from "./Appcast";
import { UpdateFeed } from "./UpdateFeed";
import { UpdatePhase } from "./UpdatePhase";
import { UpdatePreferences } from "./UpdatePreferences";
import { UpdateTurns } from "./UpdateTurns";

// #region Types

/** What the updates read from the shell: the installed build's settings, its feeds, and the installer. */
export type UpdateShell = Pick<ShellTransport, "updateSettings" | "updateFeed" | "installUpdate" | "onUpdateProgress">;

/** The query path the updater uses to ask about channels and releases. */
export type UpdateCore = Pick<OhmKernel, "query">;

/** The installed build and what reads its updates, once the shell has said it is installed. */
interface InstalledUpdates {
    /** The shell that serves and installs this copy's updates. */
    readonly shell: UpdateShell;
    /** The core that answers update queries. */
    readonly core: UpdateCore;
    /** The settings the shell read at launch. */
    readonly settings: ShellUpdateSettings;
    /** The channels the core offers and follows. */
    readonly channels: UpdateChannelSelection;
}

// #endregion

/**
 * The updates of an installed Ohm for Windows, as BrowserSoftwareUpdateService
 * keeps the Mac's: whether it checks by itself, the channel it follows, and
 * where an update stands. The core decides the channel (`UpdateChannels`),
 * which release a feed offers (`ChooseUpdateCandidate`) and, asked again
 * just before an install, whether it is still newer (`UpdateIsNewer`); this
 * keeps the transport, the feed's parser, the schedule and the bytes. The
 * feed is the one the installed build's update.json names, read through the
 * shell; the shell downloads a release, checks it is as long as the feed
 * said and carries the signature of the key Ohm's releases are signed
 * with, and only then runs its installer, which opens Ohm again.
 */
export class SoftwareUpdates {
    // #region Static Variables

    /** Sparkle's scheduled check, as the Mac's SUScheduledCheckInterval sets it. */
    private static readonly checkInterval = 60 * 60 * 1000;

    /** A launch checks once it has settled, unless a check ran within the interval. */
    private static readonly launchDelay = 30 * 1000;

    /** A scheduled check that found another check or an update under way tries again after this long. */
    private static readonly skippedCheckDelay = 5 * 60 * 1000;

    /** The platform whose update rules the core applies. */
    private static readonly platform = DevicePlatform.windows;
    /** Formats the core's notice for an offered update. */
    private static readonly textFormat = TextFormat.shared;

    /** Software updates shared by the window and Settings. */
    public static readonly shared = new SoftwareUpdates();

    // #endregion

    // #region Variables

    /** The settings and time of the last check kept between launches. */
    private readonly preferences: UpdatePreferences;
    /** The builds for which this window has already shown an automatic notice. */
    private readonly announced: Set<bigint>;
    /** The shell and followed channel of an installed copy. */
    private installed = $state.raw<InstalledUpdates | null>(null);
    /** The update status the settings present. */
    private current = $state.raw<UpdatePhase>(UpdatePhase.idle);
    private widgetHidden = $state(false);

    /** The current update as reported to the sidebar's widget query. */
    public get widget(): SidebarWidgetUpdate | null {
        if (!this.installed) return null;
        const phase = this.current;
        return {
            step: phase.step,
            title: phase.release?.title ?? null,
            version: phase.release?.version ?? null,
            build: phase.release?.build.toString() ?? null,
            message: phase.release ? null : phase.detail,
            progress: phase.progress,
            hidden: this.widgetHidden,
            canSkip: phase.offerChannel !== null,
        };
    }
    /** The reactive copy of the automatic-check preference. */
    private automatic = $state(true);
    /** The pending scheduled check, if any. */
    private timer: ReturnType<typeof setTimeout> | null;

    /**
     * The current check or install: a change of channel, a newer check or
     * an install begins a turn, so an answer that arrives for an earlier one
     * applies nothing and a withdrawn install never reaches the shell.
     */
    private readonly turns: UpdateTurns;

    /** The current choice of channel, so an older choice's answer never replaces a newer one's. */
    private channelChoice: object | null = null;

    /** Whether this Ohm is installed, so it can update. */
    public get isEnabled(): boolean {
        return this.installed !== null;
    }

    /** The status and actions shown in the settings. */
    public get phase(): UpdatePhase {
        return this.current;
    }

    /** Whether the automatic-check control is on. */
    public get checksAutomatically(): boolean {
        return this.automatic;
    }

    /** The channel the updates follow, or null where nothing is followed. */
    public get channel(): UpdateChannel | null {
        return this.installed?.channels.followed ?? null;
    }

    /** The channels the picker offers. */
    public get channels(): readonly UpdateChannel[] {
        return this.installed?.channels.offered ?? [];
    }

    /** The picker's choices, each offered channel by its title. */
    public get channelChoices(): readonly Choice<UpdateChannel | null>[] {
        return this.channels.map((channel) => ({ value: channel, label: channel.title }));
    }

    /** Whether there is a channel to choose: with one offered, the picker is left out. */
    public get offersChoice(): boolean {
        return this.channels.length > 1;
    }

    /** The note under the group: the followed channel's guidance, or why a copy never installed cannot update. */
    public get guidance(): string {
        return this.channel?.guidance ?? UpdateLabel.uninstalled.text;
    }

    // #endregion

    // #region Constructors

    /** Starts with the persisted check preference and no installed copy identified. */
    public constructor() {
        this.preferences = new UpdatePreferences();
        this.announced = new Set();
        this.timer = null;
        this.turns = new UpdateTurns();
        this.automatic = this.preferences.checksAutomatically;
    }

    // #endregion

    // #region Actions - Launch

    /**
     * Uses this build's update settings from the shell and asks the core
     * which channel it follows; `automatic` starts the scheduled checks.
     */
    public async start(
        shell: UpdateShell,
        core: UpdateCore,
        automatic: boolean,
        installedBuild?: ShellUpdateSettings | null,
    ): Promise<void> {
        const settings = installedBuild === undefined ? await shell.updateSettings().catch(() => null) : installedBuild;
        shell.onUpdateProgress = (received, total): void => {
            this.current = this.current.progressed(received, total);
        };
        if (settings) {
            const packaged = UpdateChannel.named(settings.channel) ?? null;
            const channels = await core.query(
                UpdateChannels({
                    platform: SoftwareUpdates.platform,
                    published: UpdateFeed.published,
                    packaged,
                    previouslyPackaged: this.preferences.packagedChannel,
                    saved: this.preferences.channel,
                    fallback: UpdateChannel.development,
                }),
            );
            this.preferences.setPackagedChannel(packaged);
            if (channels.forgetsSaved) this.preferences.setChannel(null);
            this.installed = { shell, core, settings, channels };
        }
        if (automatic) this.schedule(SoftwareUpdates.launchDelay);
    }

    // #endregion

    // #region Actions - Choices

    /** Saves the preference and adjusts the pending check to match. */
    public setChecksAutomatically(checks: boolean): void {
        this.preferences.setChecksAutomatically(checks);
        this.automatic = checks;
        this.schedule(0);
    }

    /** Follows `channel`, as the Update channel picker chooses it. */
    public async setChannel(channel: UpdateChannel | null): Promise<void> {
        const installed = this.installed;
        if (!installed || !channel || !installed.channels.offered.includes(channel)) return;
        this.turns.begin();
        const choice = {};
        this.channelChoice = choice;
        if (!this.current.isInstalling) this.current = UpdatePhase.idle;
        const packaged = UpdateChannel.named(installed.settings.channel) ?? null;
        try {
            const channels = await installed.core.query(
                UpdateChannels({
                    platform: SoftwareUpdates.platform,
                    published: UpdateFeed.published,
                    packaged,
                    previouslyPackaged: packaged,
                    saved: channel,
                    fallback: UpdateChannel.development,
                }),
            );
            if (this.channelChoice !== choice) return;
            this.preferences.setChannel(channel);
            this.installed = { ...installed, channels };
        } finally {
            if (this.channelChoice === choice) this.channelChoice = null;
        }
    }

    // #endregion

    // #region Actions - Commands

    /** Puts a settled outcome away, as the Mac's Dismiss does. */
    public dismiss(): void {
        if (this.current.step.offers.includes(UpdateCommand.dismiss)) this.current = UpdatePhase.idle;
    }

    /** Keeps the current update in About while removing its card until a manual check. */
    public hideWidget(): void {
        this.widgetHidden = true;
    }

    /** Skips this exact offer and puts the status away. */
    public skip(): void {
        const { release, offerChannel } = this.current;
        if (!release || !offerChannel) return;
        this.preferences.skip(release.build);
        this.turns.begin();
        this.current = UpdatePhase.idle;
    }

    /**
     * Asks the feed for an update, as the person's Check for Updates… does.
     * Answers whether it asked: none does while another check or an update is under way.
     */
    public async check(automatic = false): Promise<boolean> {
        const installed = this.installed;
        const channel = installed?.channels.followed;
        if (!installed || !channel || this.channelChoice || this.current.step.isWorking) return false;
        // Each check is its own turn: a newer check, another channel or an install makes this one's answers stale.
        const turn = this.turns.begin();
        if (!automatic) {
            this.widgetHidden = false;
            this.current = UpdatePhase.checking;
        }
        this.preferences.setLastCheck(Date.now());
        const feed = await installed.shell.updateFeed(UpdateFeed.of(channel).name).catch(() => null);
        if (!this.follows(turn, channel)) return true;
        const releases = feed === null ? null : Appcast.releasesIn(feed);
        if (releases === null) {
            if (!automatic) this.current = UpdatePhase.failed(UpdateFailure.unreachable);
            return true;
        }
        const release = await this.newest(installed, channel, releases);
        if (!this.follows(turn, channel)) return true;
        if (!release) {
            if (!automatic || this.current.step.offers.includes(UpdateCommand.install)) {
                this.current = UpdatePhase.upToDate;
            }
            return true;
        }
        this.current = UpdatePhase.available(release, channel);
        if (automatic && !this.announced.has(release.build)) {
            this.announced.add(release.build);
            WindowNotices.shared.post({
                message: SoftwareUpdates.textFormat.format(ToastNotice.updateAvailable.text, [release.version]),
                symbol: ToastNotice.updateAvailable.symbol,
            });
        }
        return true;
    }

    /**
     * Downloads the offered release, which the shell checks against the key
     * Ohm's releases are signed with, then installs it: Ohm quits for the
     * installer, which opens it again. The build is read from the shell
     * again and the core asked once more whether the release is newer; the
     * install is its own turn, asked after every wait whether it still
     * holds, and the shell is asked to install nothing the core refused, no
     * release the settings no longer show, and nothing when the build
     * cannot be read now.
     */
    public async install(): Promise<void> {
        const installed = this.installed;
        const release = this.current.release;
        const channel = this.current.offerChannel;
        if (!installed || !release || !channel || !this.followsChannel(channel)) return;
        // Downloading offers no Install, so a second press asks nothing; a check still out applies nothing.
        const turn = this.turns.begin();
        this.current = UpdatePhase.downloading(release);
        const settings = await installed.shell.updateSettings().catch(() => null);
        if (!this.holdsInstall(turn, release, channel)) return;
        if (!settings) {
            this.current = UpdatePhase.failed(UpdateFailure.unavailable);
            return;
        }
        let newer: boolean;
        try {
            newer = await installed.core.query(
                UpdateIsNewer({
                    platform: SoftwareUpdates.platform,
                    runningBuild: BigInt(settings.build),
                    runningVersion: settings.version,
                    offeredBuild: release.build,
                    offeredVersion: release.shownVersion,
                }),
            );
        } catch (error) {
            if (this.holdsInstall(turn, release, channel)) this.current = UpdatePhase.failed(UpdateFailure.unavailable);
            if (!(error instanceof CoreRejection)) throw error;
            return;
        }
        // Immediately before the request: the install still holds and the settings still show this release.
        if (!this.holdsInstall(turn, release, channel)) return;
        if (!newer) {
            this.current = UpdatePhase.upToDate;
            return;
        }
        const outcome = await installed.shell
            .installUpdate(release.url, release.length, release.signature)
            .catch(() => ({ result: "failed", reason: "unavailable" }) as const);
        // The shell had the request; its answer is this release's, while the settings still show it.
        if (this.current.release !== release) return;
        this.current =
            "reason" in outcome
                ? UpdatePhase.failed(UpdateFailure.named(outcome.reason) ?? UpdateFailure.unavailable)
                : UpdatePhase.installing(release);
    }

    /**
     * Whether the install of `release` begun as `turn` still holds and the
     * settings still show it. One a change of channel overtook before the
     * shell was asked downloaded nothing, so the settings go back to idle.
     */
    private holdsInstall(turn: number, release: UpdateRelease, channel: UpdateChannel): boolean {
        if (this.follows(turn, channel) && this.current.release === release) return true;
        if (this.current.release === release) this.current = UpdatePhase.idle;
        return false;
    }

    /** Whether the core has settled a choice and this is still the followed channel. */
    private followsChannel(channel: UpdateChannel): boolean {
        return this.channelChoice === null && this.channel === channel;
    }

    /** Whether a check or install may still act on behalf of this channel. */
    private follows(turn: number, channel: UpdateChannel): boolean {
        return this.turns.holds(turn) && this.followsChannel(channel);
    }

    /** The release the core offers of `releases`, or null when none is newer. */
    private async newest(
        installed: InstalledUpdates,
        channel: UpdateChannel,
        releases: readonly UpdateRelease[],
    ): Promise<UpdateRelease | null> {
        const choice = await installed.core.query(
            ChooseUpdateCandidate({
                platform: SoftwareUpdates.platform,
                channel,
                runningBuild: BigInt(installed.settings.build),
                runningVersion: installed.settings.version,
                candidates: releases.map((release) => ({
                    build: release.build,
                    version: release.shownVersion,
                    tag: release.tag,
                })),
                skippedBuild: this.preferences.skippedBuild,
            }),
        );
        return choice.index === null ? null : (releases[choice.index] ?? null);
    }

    // #endregion

    // #region Actions - Schedule

    /** Schedules the next automatic check, an interval after the last one and no sooner than `soonest`. */
    private schedule(soonest: number): void {
        if (this.timer) clearTimeout(this.timer);
        this.timer = null;
        if (!this.automatic || !this.installed) return;
        const due = Math.max(this.preferences.lastCheck + SoftwareUpdates.checkInterval - Date.now(), soonest);
        this.timer = setTimeout(
            () => {
                // A check that didn't ask leaves the last check overdue, so it waits a while rather than asking again at once.
                let asked = true;
                void this.check(true)
                    .then((checked) => {
                        asked = checked;
                    })
                    .finally(() => this.schedule(asked ? 0 : SoftwareUpdates.skippedCheckDelay));
            },
            Math.min(due, SoftwareUpdates.checkInterval),
        );
    }

    // #endregion
}

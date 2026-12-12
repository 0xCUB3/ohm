import { type AnswerOfQuery, type Query, SetupBusy } from "@ohm/contracts";
import {
    CoreRejection,
    type DefaultBrowserState,
    type OwnerVerification,
    OwnerVerificationOutcome,
    type ShellNoticeKind,
    type ShellTransport,
    type ShellUpdateInstall,
    type ShellUpdateSettings,
} from "@ohm/core-client";

import type { UpdateCore } from "../updates/SoftwareUpdates.svelte";
import type { DevEngine } from "./DevEngine";

// #region Types

/** What the snapshot harness reads from the fixture it asked for. */
interface ShellSnapshotFixtureHost {
    ohmShellSnapshotFixture?: ShellSnapshotFixture;
}

/**
 * The shell's readings a development window has no shell to give: an
 * installed build's update settings, its feed and installer, the system's
 * default-browser answer, and the shell's notices.
 */
export type ShellStandIn = Pick<
    ShellTransport,
    | "updateSettings"
    | "updateFeed"
    | "installUpdate"
    | "onUpdateProgress"
    | "defaultBrowser"
    | "openDefaultApps"
    | "onUnavailable"
    | "onNotice"
    | "verifyOwner"
> &
    Pick<ShellSnapshotFixture, "coreForUpdates">;

/** What the next feed request answers: its text, nothing, or nothing yet. */
interface FeedReply {
    readonly text: string | null;
    readonly holds: boolean;
}

// #endregion

/**
 * Stands in for the readings Ohm's shell gives a window, for the desktop
 * snapshot harness alone: what an installed build's update.json says, what
 * its feed and installer answer, what Windows says about the default
 * browser, and a native "unavailable" notice. Each enters exactly where the
 * shell's own value enters, so the interface is driven as an installed
 * Ohm drives it; the fixture sets no interface state. Loaded only when
 * the session's address asks for it.
 */
export class ShellSnapshotFixture implements ShellStandIn {
    // #region Static Variables

    /** The installed build the fixture reports, as packaging writes update.json. */
    private static readonly installed: ShellUpdateSettings = Object.freeze({
        version: "0.11.90",
        build: 1090,
        channel: "development",
        feedBase: "https://updates.invalid/",
    });

    private static readonly sparkle = "http://www.andymatuschak.org/xml-namespaces/sparkle";

    // #endregion

    // #region Variables

    /** Called by the window's notices, as the shell calls them. */
    public onUnavailable: ((feature: number) => void) | undefined;
    public onNotice: ((message: string, kind: ShellNoticeKind) => void) | undefined;
    public onUpdateProgress: ((received: number, total: number) => void) | undefined;

    private feed: FeedReply;
    private heldFeed: ((text: string | null) => void) | null;
    private heldInstall: ((outcome: ShellUpdateInstall) => void) | null;
    private progress: readonly [received: number, total: number] | null;
    private outcome: ShellUpdateInstall | null;
    private defaultBrowserAnswer: DefaultBrowserState | null;
    private requests: number;

    /** The system’s answer, or null while its prompt is held by the harness. */
    private verification: OwnerVerification | null = OwnerVerificationOutcome.unavailable.name;

    /** Answers the held prompt even after Ohm stops waiting. */
    private heldVerification: ((answer: OwnerVerification) => void) | null = null;

    /** Whether Ohm has sent a verification request that the harness is holding. */
    public get isVerificationHeld(): boolean {
        return this.heldVerification !== null;
    }

    /** Whether to refuse the next query from the updater. */
    private refusesNextUpdateQuery = false;

    /** The settings the next read answers in place of the installed build's, once; undefined reads as installed. */
    private nextSettings: ShellUpdateSettings | null | undefined;

    /** How many times the interface asked the shell to install an update. */
    public get installRequests(): number {
        return this.requests;
    }

    // #endregion

    // #region Constructors

    private constructor() {
        this.onUnavailable = undefined;
        this.onNotice = undefined;
        this.onUpdateProgress = undefined;
        this.feed = { text: ShellSnapshotFixture.appcast([]), holds: false };
        this.heldFeed = null;
        this.heldInstall = null;
        this.progress = null;
        this.outcome = null;
        this.defaultBrowserAnswer = null;
        this.requests = 0;
        this.nextSettings = undefined;
    }

    // #endregion

    // #region Actions - Binding

    /** Stands in for the shell of the development engine's window, and shows itself to the harness. */
    public static install(development: DevEngine): ShellSnapshotFixture {
        const fixture = new ShellSnapshotFixture();
        development.shellStandIn = fixture;
        (globalThis as ShellSnapshotFixtureHost).ohmShellSnapshotFixture = fixture;
        return fixture;
    }

    // #endregion

    // #region Actions - Updates

    /** Supplies the updater's queries, with a one-shot core refusal available to the harness. */
    public coreForUpdates(core: UpdateCore): UpdateCore {
        return {
            query: async <Q extends Query>(question: Q): Promise<AnswerOfQuery<Q>> => {
                if (!this.refusesNextUpdateQuery) return core.query(question);
                this.refusesNextUpdateQuery = false;
                throw new CoreRejection(SetupBusy());
            },
        };
    }

    /** The next query from the updater rejects in the same way as a refusal from the core. */
    public refuseNextUpdateQuery(): void {
        this.refusesNextUpdateQuery = true;
    }

    /** The installed build's update settings, or what the next read was told to answer. */
    public updateSettings(): Promise<ShellUpdateSettings | null> {
        const next = this.nextSettings;
        this.nextSettings = undefined;
        return Promise.resolve(next === undefined ? ShellSnapshotFixture.installed : next);
    }

    /** The next read of the settings finds the installed build now at `build`, showing `version`. */
    public reinstalled(version: string, build: number): void {
        this.nextSettings = { ...ShellSnapshotFixture.installed, version, build };
    }

    /** The next read of the settings finds none, as a shell that cannot read update.json answers. */
    public unreadableSettings(): void {
        this.nextSettings = null;
    }

    /** The feed's text, as the next check finds it. */
    public updateFeed(_name: string): Promise<string | null> {
        const reply = this.feed;
        if (!reply.holds) return Promise.resolve(reply.text);
        return new Promise((resolve) => {
            this.heldFeed = resolve;
        });
    }

    /** Downloads nothing: reports the progress it was told to and answers the outcome it was told to. */
    public installUpdate(_url: string, _length: number, _signature: string): Promise<ShellUpdateInstall> {
        this.requests += 1;
        const progress = this.progress;
        if (progress) this.onUpdateProgress?.(progress[0], progress[1]);
        const outcome = this.outcome;
        if (outcome) return Promise.resolve(outcome);
        return new Promise((resolve) => {
            this.heldInstall = resolve;
        });
    }

    /** The next check finds `version`, build `build`, for Windows. */
    public offer(version: string, build: number): void {
        this.feed = { text: ShellSnapshotFixture.appcast([[version, build]]), holds: false };
    }

    /** The next check finds nothing newer than the installed build. */
    public upToDate(): void {
        this.feed = { text: ShellSnapshotFixture.appcast([["0.11.80", 1080]]), holds: false };
    }

    /** The next check finds `text`, as a feed's server sent it. */
    public feedDocument(text: string): void {
        this.feed = { text, holds: false };
    }

    /** The next check reaches no feed. */
    public unreachable(): void {
        this.feed = { text: null, holds: false };
    }

    /** The next check waits until `releaseFeed`. */
    public holdFeed(): void {
        this.feed = { text: this.feed.text, holds: true };
    }

    /** Answers the waiting check with what the feed now says, and stops holding the next. */
    public releaseFeed(): void {
        const resolve = this.heldFeed;
        this.feed = { text: this.feed.text, holds: false };
        this.heldFeed = null;
        resolve?.(this.feed.text);
    }

    /** The next install reports `received` of `total` bytes and waits until `releaseInstall`. */
    public holdInstall(received: number, total: number): void {
        this.progress = [received, total];
        this.outcome = null;
    }

    /** Answers the waiting install, and every later one, with `outcome`. */
    public releaseInstall(outcome: ShellUpdateInstall): void {
        const resolve = this.heldInstall;
        this.outcome = outcome;
        this.progress = null;
        this.heldInstall = null;
        resolve?.(outcome);
    }

    // #endregion

    // #region Actions - Default Browser

    /** What Windows answers the next check, or null where the engine cannot ask. */
    public answerDefaultBrowser(answer: DefaultBrowserState | null): void {
        this.defaultBrowserAnswer = answer;
    }

    public defaultBrowser(): Promise<DefaultBrowserState | null> {
        return Promise.resolve(this.defaultBrowserAnswer);
    }

    public openDefaultApps(): Promise<boolean> {
        return Promise.resolve(true);
    }

    // #endregion

    // #region Actions - Verification

    /** Answers any outstanding prompt and sets what the next verification will find. */
    public answerVerification(answer: OwnerVerification): void {
        this.verification = answer;
        this.heldVerification?.(answer);
        this.heldVerification = null;
    }

    /** Holds the next prompt so the harness can cancel Ohm’s wait before Windows answers. */
    public holdVerification(): void {
        this.verification = null;
    }

    /** Answers or holds the verification, letting Ohm abandon the prompt as the real channel does. */
    public verifyOwner(_reason: string, signal?: AbortSignal): Promise<OwnerVerification> {
        if (this.verification !== null) return Promise.resolve(this.verification);
        return new Promise((resolve, reject) => {
            signal?.throwIfAborted();
            const abort = (): void => reject(signal?.reason);
            signal?.addEventListener("abort", abort, { once: true });
            this.heldVerification = (answer) => {
                signal?.removeEventListener("abort", abort);
                resolve(answer);
            };
        });
    }

    // #endregion

    // #region Actions - Notices

    /** Reports, as the shell does, that Chromium would have shown the feature numbered `feature`. */
    public unavailable(feature: number): void {
        this.onUnavailable?.(feature);
    }

    // #endregion

    // #region Actions - Feed

    /** A Sparkle feed listing each release in `releases` for Windows, as the release workflow writes one. */
    private static appcast(releases: readonly (readonly [version: string, build: number])[]): string {
        const items = releases.map(
            ([version, build]) => `<item>
    <title>Ohm ${version}</title>
    <sparkle:version>${build}</sparkle:version>
    <sparkle:shortVersionString>${version}</sparkle:shortVersionString>
    <enclosure url="https://updates.invalid/Ohm-${version}-Setup.exe" length="1048576" sparkle:os="windows"
        sparkle:edSignature="AAAA" type="application/octet-stream"/>
</item>`,
        );
        return `<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="${ShellSnapshotFixture.sparkle}"><channel><title>Ohm</title>
${items.join("\n")}
</channel></rss>`;
    }

    // #endregion
}

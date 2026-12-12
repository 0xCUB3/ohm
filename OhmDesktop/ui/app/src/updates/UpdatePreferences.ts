import { UpdateChannel } from "@ohm/contracts";

/**
 * What an installed Ohm for Windows keeps about its updates in the window's
 * storage, as BrowserSoftwareUpdateService keeps the Mac's in its defaults:
 * whether it checks by itself, the channel the person chose, the channel the
 * last build was packaged for, and when it last checked. Storage a window
 * cannot keep reads as nothing kept.
 */
export class UpdatePreferences {
    // #region Static Variables

    private static readonly automaticKey = "ohm.softwareUpdates.checksAutomatically";
    private static readonly channelKey = "ohm.softwareUpdates.channel";
    private static readonly packagedKey = "ohm.softwareUpdates.packagedChannel";
    private static readonly lastCheckKey = "ohm.softwareUpdates.lastCheck";
    private static readonly skippedBuildKey = "ohm.softwareUpdates.skippedBuild";
    private static readonly off = "0";
    private static readonly on = "1";

    // #endregion

    // #region Variables

    /** Whether the updater checks by itself, which it does until the person turns it off. */
    public get checksAutomatically(): boolean {
        return this.read(UpdatePreferences.automaticKey) !== UpdatePreferences.off;
    }

    /** The channel the person chose, or null where they chose none this build knows. */
    public get channel(): UpdateChannel | null {
        return UpdateChannel.named(this.read(UpdatePreferences.channelKey)) ?? null;
    }

    /** The channel the build before this one was packaged for, or null before any build recorded one. */
    public get packagedChannel(): UpdateChannel | null {
        return UpdateChannel.named(this.read(UpdatePreferences.packagedKey)) ?? null;
    }

    /** When the last check asked the feed, in milliseconds since the epoch, or 0 before any did. */
    public get lastCheck(): number {
        return Number(this.read(UpdatePreferences.lastCheckKey) ?? 0);
    }

    /** The exact build the person skipped. */
    public get skippedBuild(): bigint | null {
        const build = this.read(UpdatePreferences.skippedBuildKey);
        return build && /^\d+$/.test(build) ? BigInt(build) : null;
    }

    // #endregion

    // #region Mutators

    public setChecksAutomatically(checks: boolean): void {
        this.write(UpdatePreferences.automaticKey, checks ? UpdatePreferences.on : UpdatePreferences.off);
    }

    public setChannel(channel: UpdateChannel | null): void {
        this.write(UpdatePreferences.channelKey, channel?.name ?? null);
    }

    public setPackagedChannel(channel: UpdateChannel | null): void {
        this.write(UpdatePreferences.packagedKey, channel?.name ?? null);
    }

    public setLastCheck(time: number): void {
        this.write(UpdatePreferences.lastCheckKey, String(time));
    }

    public skip(build: bigint): void {
        this.write(UpdatePreferences.skippedBuildKey, String(build));
    }

    private read(key: string): string | null {
        try {
            return localStorage.getItem(key);
        } catch {
            return null;
        }
    }

    private write(key: string, value: string | null): void {
        try {
            if (value === null) localStorage.removeItem(key);
            else localStorage.setItem(key, value);
        } catch {
            // A window that can't keep it checks as it ships.
        }
    }

    // #endregion
}

import { LockAllSpaces } from "@ohm/contracts";
import type { OhmKernel, ShellTransport } from "@ohm/core-client";

/** Locks protected Spaces when this app gives up the foreground, as the Mac's scene does. */
export class SpaceInactivityLock {
    // #region Static Variables

    /** How long a different Ohm window has to report that it took the foreground. */
    private static readonly handOver = 300;

    // #endregion

    // #region Variables

    private readonly core: OhmKernel;
    private readonly shell: ShellTransport;
    private readonly channel: BroadcastChannel;
    private lastActive = performance.timeOrigin + performance.now();
    private wasActive: boolean;
    private timer = 0;

    // #endregion

    // #region Constructors

    /** Starts with the shell's current activity and the channel shared by Ohm windows. */
    public constructor(core: OhmKernel, shell: ShellTransport, channel: BroadcastChannel) {
        this.core = core;
        this.shell = shell;
        this.channel = channel;
        this.wasActive = shell.frame.active;
    }

    // #endregion

    // #region Actions - Activity

    /** Follows shell activity and returns the cleanup for this window. */
    public listen(): () => void {
        this.channel.onmessage = (event: MessageEvent<{ readonly active: boolean; readonly at: number }>) => {
            if (event.data.active) this.lastActive = Math.max(this.lastActive, event.data.at);
        };
        const stop = this.shell.subscribeFrame(() => this.changed());
        return () => {
            stop();
            clearTimeout(this.timer);
            this.channel.close();
        };
    }

    private changed(): void {
        const active = this.shell.frame.active;
        if (active === this.wasActive) return;
        this.wasActive = active;
        const at = performance.timeOrigin + performance.now();
        if (active) {
            this.lastActive = at;
            clearTimeout(this.timer);
            this.channel.postMessage({ active: true, at });
            return;
        }
        clearTimeout(this.timer);
        this.timer = window.setTimeout(() => {
            if (!this.shell.frame.active && this.lastActive <= at)
                void this.core.send(LockAllSpaces({ sceneWentInactive: true })).catch(() => undefined);
        }, SpaceInactivityLock.handOver);
    }

    // #endregion
}

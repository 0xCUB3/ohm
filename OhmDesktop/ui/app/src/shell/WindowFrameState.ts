import { WindowChromeLabel } from "@ohm/contracts";
import type { ShellFrame, ShellTransport } from "@ohm/core-client";

import { FollowedStore } from "../core/FollowedStore";

/**
 * Tracks a shell window's frame state (active, maximized, fullscreen) and
 * provides the Windows caption button glyphs, labels, and window actions.
 */
export class WindowFrameState {
    // #region Static Variables

    private static readonly frameReaders = new WeakMap<ShellTransport, () => ShellFrame>();

    /** Windows' own caption glyphs (Segoe Fluent Icons / Segoe MDL2 Assets). */
    public static readonly glyphs = {
        minimize: "\ue921",
        maximize: "\ue922",
        restore: "\ue923",
        close: "\ue8bb",
    } as const;

    // #endregion

    // #region Variables

    private readonly readShell: () => ShellTransport;

    /** The shell's latest window frame state. */
    public get frame(): ShellFrame {
        return WindowFrameState.frameOf(this.readShell());
    }

    /** The minimize button's accessible label and tooltip. */
    public get minimizeLabel(): string {
        return WindowChromeLabel.minimize.text;
    }

    /** The maximize/restore button's accessible label. */
    public get maximizeAriaLabel(): string {
        return this.frame.maximized ? WindowChromeLabel.restore.text : WindowChromeLabel.maximize.text;
    }

    /** The maximize/restore button's tooltip. */
    public get maximizeTitle(): string {
        return this.frame.maximized ? WindowChromeLabel.restoreDown.text : WindowChromeLabel.maximize.text;
    }

    /** The caption glyph shown on the maximize/restore button. */
    public get maximizeGlyph(): string {
        return this.frame.maximized ? WindowFrameState.glyphs.restore : WindowFrameState.glyphs.maximize;
    }

    /** The close button's accessible label and tooltip. */
    public get closeLabel(): string {
        return WindowChromeLabel.close.text;
    }

    // #endregion

    // #region Constructors

    /** Creates a frame controller reading the active `ShellTransport`. */
    public constructor(readShell: () => ShellTransport) {
        this.readShell = readShell;
    }

    // #endregion

    // #region Actions - Frame

    /**
     * The window's state as the shell last reported it, tracked reactively.
     * The desktop host reports committed frame flags. The OS owns the frame
     * transition, so its caption and fullscreen chrome follow these flags.
     */
    public static frameOf(shell: ShellTransport): ShellFrame {
        let read = WindowFrameState.frameReaders.get(shell);
        if (!read) {
            read = FollowedStore.reader(
                (listener) => shell.subscribeFrame(listener),
                () => shell.frame,
            );
            WindowFrameState.frameReaders.set(shell, read);
        }
        return read();
    }

    /**
     * Whether the window has no rounded corner for the page card to follow:
     * maximized or full screen, or a window the shell doesn't frame.
     */
    public static isCornerless(shell: ShellTransport | null): boolean {
        if (!shell) return true;
        const frame = WindowFrameState.frameOf(shell);
        return frame.maximized || frame.fullscreen;
    }

    /** Keeps the host's maximize hit target aligned with the drawn button. */
    public followMaximize(button: HTMLButtonElement): () => void {
        const shell = this.readShell();
        const report = (): void => {
            void shell.maximizeButtonBounds(button.getBoundingClientRect()).catch(() => undefined);
        };
        const size = new ResizeObserver(report);
        size.observe(button);
        window.addEventListener("resize", report);
        return (): void => {
            size.disconnect();
            window.removeEventListener("resize", report);
            void shell.maximizeButtonBounds(null).catch(() => undefined);
        };
    }

    /** Minimizes the window. */
    public minimize(): void {
        void this.readShell().window("minimize");
    }

    /** Toggles the window between maximized and restored states. */
    public maximize(): void {
        void this.readShell().window("maximize");
    }

    /** Requests that the window close. */
    public requestClose(): void {
        void this.readShell().window("requestClose");
    }

    // #endregion
}

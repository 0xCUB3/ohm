import type { CoreReply } from "./CoreTransport";
import { ReplyStatus } from "./ReplyStatus";
import type { ShellChannel } from "./ShellChannel";

// #region Types

/**
 * What Windows says about Ohm as the browser that opens links: Ohm
 * opens them, another browser does, Ohm isn't registered with Windows as a
 * browser (it isn't installed), or Windows couldn't say.
 */
export type DefaultBrowserState = (typeof DefaultBrowserOutcome.all)[number]["name"];

interface DefaultBrowserPayload {
    readonly state?: string;
}

// #endregion

/**
 * Decodes `DesktopBridge::CheckDefaultBrowser`'s reply into one of the four
 * known Windows default-browser states, falling back to `unknown`.
 */
export class DefaultBrowserOutcome<Name extends string = string> {
    // #region Static Variables

    public static readonly isDefault = new DefaultBrowserOutcome("isDefault");
    public static readonly notDefault = new DefaultBrowserOutcome("notDefault");
    public static readonly unregistered = new DefaultBrowserOutcome("unregistered");
    public static readonly unknown = new DefaultBrowserOutcome("unknown");

    /** Every default-browser state the Windows shell reports. */
    public static readonly all = [
        DefaultBrowserOutcome.isDefault,
        DefaultBrowserOutcome.notDefault,
        DefaultBrowserOutcome.unregistered,
        DefaultBrowserOutcome.unknown,
    ] as const;

    // #endregion

    // #region Variables

    /** The wire state name returned by `DefaultBrowserStateName`. */
    public readonly name: Name;

    // #endregion

    // #region Constructors

    private constructor(name: Name) {
        this.name = name;
    }

    // #endregion

    // #region Actions - Decoding

    /** Decodes `reply` from `"defaultBrowser"`, or returns null when the shell could not ask. */
    public static fromReply(reply: CoreReply, channel: ShellChannel): DefaultBrowserState | null {
        if (!ReplyStatus.from(reply.status).isOk) return null;
        const { state } = channel.decodeJson<DefaultBrowserPayload>(reply.bytes);
        return (
            DefaultBrowserOutcome.all.find((candidate) => candidate.name === state) ?? DefaultBrowserOutcome.unknown
        ).name;
    }

    // #endregion
}

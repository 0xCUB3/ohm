import { UpdateChannel } from "@ohm/contracts";

/**
 * The Windows feed each of the core's update channels is read from, beside
 * the installed build's other feeds, as the Mac's
 * `BrowserSoftwareUpdateChannel.feedURL` names its own: Stable's and
 * Nightly's builds share `appcast-windows.xml`, Nightly's naming their
 * channel; Development and Experimental have feeds of their own. Only a
 * channel whose Windows feed releases publish can be followed.
 */
export class UpdateFeed {
    // #region Static Variables

    public static readonly stable = new UpdateFeed(UpdateChannel.stable, "appcast-windows.xml", false);
    public static readonly nightly = new UpdateFeed(UpdateChannel.nightly, "appcast-windows.xml", false);
    public static readonly development = new UpdateFeed(
        UpdateChannel.development,
        "appcast-development-windows.xml",
        true,
    );
    public static readonly experimental = new UpdateFeed(
        UpdateChannel.experimental,
        "appcast-experimental-windows.xml",
        false,
    );
    public static readonly all: readonly UpdateFeed[] = [
        UpdateFeed.stable,
        UpdateFeed.nightly,
        UpdateFeed.development,
        UpdateFeed.experimental,
    ];

    /** The channels whose Windows feed releases publish, which the core may offer. */
    public static readonly published: readonly UpdateChannel[] = UpdateFeed.all
        .filter((feed) => feed.isPublished)
        .map((feed) => feed.channel);

    // #endregion

    // #region Variables

    /** The channel the feed carries. */
    public readonly channel: UpdateChannel;

    /** The feed's file name, as the shell asks for it beside the installed build's feeds. */
    public readonly name: string;

    /** Whether releases publish the feed yet. */
    public readonly isPublished: boolean;

    // #endregion

    // #region Constructors

    private constructor(channel: UpdateChannel, name: string, isPublished: boolean) {
        this.channel = channel;
        this.name = name;
        this.isPublished = isPublished;
    }

    // #endregion

    // #region Actions - Lookup

    /** The Windows feed of `channel`. */
    public static of(channel: UpdateChannel): UpdateFeed {
        const feed = UpdateFeed.all.find((candidate) => candidate.channel === channel);
        // Every core channel has a member here; a channel without one means the core gained a channel Windows has no feed for.
        if (!feed) throw new Error(`Windows has no update feed for the ${channel.name} channel.`);
        return feed;
    }

    // #endregion
}

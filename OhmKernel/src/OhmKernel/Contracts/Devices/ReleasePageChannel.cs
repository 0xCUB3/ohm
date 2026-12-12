namespace OhmKernel.Contracts;

/// A channel whose releases Ohm's site lists, with the updater channels that use it.
internal sealed class ReleasePageChannel {
    #region Static Variables

    internal static readonly ReleasePageChannel Stable = new("stable", UpdateChannel.Stable);
    internal static readonly ReleasePageChannel Nightly = new("nightly", UpdateChannel.Nightly);
    internal static readonly ReleasePageChannel Development = new("development", UpdateChannel.Development, UpdateChannel.Experimental);
    internal static readonly ReleasePageChannel AppStore = new("app-store");
    internal static readonly ReleasePageChannel TestFlight = new("testflight");

    #endregion

    #region Variables

    internal string Name { get; }
    private IReadOnlyList<UpdateChannel> UpdateChannels { get; }

    #endregion

    #region Constructors

    private ReleasePageChannel(string name, params UpdateChannel[] updateChannels) {
        Name = name;
        UpdateChannels = updateChannels;
    }

    #endregion

    #region Actions - Selection

    /// Whether a build packaged for this updater channel uses these release pages.
    internal bool Matches(string? channel) => Name == channel || UpdateChannels.Any(update => update.Name == channel);

    #endregion
}

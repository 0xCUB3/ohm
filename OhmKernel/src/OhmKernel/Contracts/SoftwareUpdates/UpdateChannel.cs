namespace OhmKernel.Contracts;

/// A release line an installed Ohm can update on, as the Mac's
/// `BrowserSoftwareUpdateChannel` lists them, apart from the feed address
/// each platform's updater reads it from. A channel travels as its index in
/// `All`, so `All` is append-only. Saved choices and packaged defaults use
/// its `Name`.
public sealed class UpdateChannel {
    #region Static Variables

    /// Releases for everyday use, which every release without a channel of its own belongs to.
    public static readonly UpdateChannel Stable = new(name: "stable", title: "Stable",
        guidance: "Recommended for everyday use.", acceptsOwnTag: false, offeredOnlyWhenPackaged: false);

    /// Daily builds, which also take the releases tagged for Nightly.
    public static readonly UpdateChannel Nightly = new(name: "nightly", title: "Nightly",
        guidance: "Daily builds. May be less reliable.", acceptsOwnTag: true, offeredOnlyWhenPackaged: false);

    /// Builds made several times a day, which also take the releases tagged for Development.
    public static readonly UpdateChannel Development = new(name: "development", title: "Development",
        guidance: "Updates several times a day.", acceptsOwnTag: true, offeredOnlyWhenPackaged: false);

    /// Work in testing before it reaches Development, offered only by a build
    /// packaged for it, so a normal build never shows a choice that is gone
    /// once its branch reaches Development.
    public static readonly UpdateChannel Experimental = new(name: "experimental", title: "Experimental",
        guidance: "Work in testing before it reaches Development.", acceptsOwnTag: true, offeredOnlyWhenPackaged: true);

    /// Every channel, in the order the picker lists them.
    public static IReadOnlyList<UpdateChannel> All { get; } = [Stable, Nightly, Development, Experimental];

    #endregion

    #region Variables

    /// The spelling the channel is stored and packaged by.
    public string Name { get; }

    /// What the picker calls the channel.
    [Localized]
    public string Title { get; }

    /// What following the channel means, under the picker.
    [Localized]
    public string Guidance { get; }

    /// Whether a release tagged with this channel's name belongs to it, as
    /// well as every release with no tag, which belongs to every channel.
    public bool AcceptsOwnTag { get; }

    /// Whether only a build packaged for this channel offers it.
    public bool OfferedOnlyWhenPackaged { get; }

    #endregion

    #region Constructors

    private UpdateChannel(string name, string title, string guidance, bool acceptsOwnTag, bool offeredOnlyWhenPackaged) {
        Name = name;
        Title = title;
        Guidance = guidance;
        AcceptsOwnTag = acceptsOwnTag;
        OfferedOnlyWhenPackaged = offeredOnlyWhenPackaged;
    }

    #endregion

    #region Actions - Lookup

    /// The channel stored or packaged as `name`, or null for a name no channel has.
    public static UpdateChannel? Named(string? name) => All.FirstOrDefault(channel => channel.Name == name);

    #endregion

    #region Actions - Releases

    /// Whether a release the feed tags `tag` belongs to this channel: one
    /// with no tag belongs to every channel, and a tagged one only to the
    /// channel of that name that takes its own releases, as Sparkle's
    /// allowed channels decide on the Mac.
    internal bool Accepts(string? tag) => tag is null || (AcceptsOwnTag && string.Equals(tag, Name, StringComparison.Ordinal));

    /// Whether a build packaged for `packaged` offers this channel.
    internal bool IsOfferedBy(UpdateChannel? packaged) => !OfferedOnlyWhenPackaged || packaged == this;

    #endregion
}

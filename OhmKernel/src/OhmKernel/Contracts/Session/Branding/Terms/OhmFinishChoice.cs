namespace OhmKernel.Contracts;

/// How a ohm is finished: its surface and the shadow under it, chosen together, as the Mac's
/// `BrowserOhmFinishChoice`.
public sealed class OhmFinishChoice {
    #region Static Variables

    public static readonly OhmFinishChoice Flat = new("flat", "Flat", OhmFinish.Flat, OhmDepth.None);
    public static readonly OhmFinishChoice Shadow = new("shadow", "Shadow", OhmFinish.Flat, OhmDepth.Soft);
    public static readonly OhmFinishChoice Sheen = new("sheen", "Sheen", OhmFinish.Sheen, OhmDepth.Lifted);
    public static readonly OhmFinishChoice Embossed = new("embossed", "Embossed", OhmFinish.Embossed, OhmDepth.Soft);

    public static IReadOnlyList<OhmFinishChoice> All { get; } = [Flat, Shadow, Sheen, Embossed];

    #endregion

    #region Variables

    public string Name { get; }

    /// The finish choice's name in the gallery.
    [Localized]
    public string Title { get; }

    public OhmFinish Finish { get; }

    public OhmDepth Depth { get; }

    #endregion

    #region Constructors

    private OhmFinishChoice(string name, string title, OhmFinish finish, OhmDepth depth) {
        Name = name;
        Title = title;
        Finish = finish;
        Depth = depth;
    }

    #endregion

    #region Actions - Lookup

    public static OhmFinishChoice? Named(string? name) => All.FirstOrDefault(choice => choice.Name == name);

    #endregion

    #region Actions - Looks

    /// Whether `ohm` is finished this way: its surface, and for a flat one, whether it casts a shadow,
    /// as the Mac's `BrowserOhmFinishChoice.isWorn(by:)`.
    internal bool IsWorn(SpaceOhm ohm) {
        ArgumentNullException.ThrowIfNull(ohm);
        return ohm.Finish == Finish
            && (Finish != OhmFinish.Flat || (ohm.Depth == OhmDepth.None) == (Depth == OhmDepth.None));
    }

    /// `ohm` finished this way, as the Mac's `BrowserOhmFinishChoice.applying(to:)`.
    internal SpaceOhm Applying(SpaceOhm ohm) {
        ArgumentNullException.ThrowIfNull(ohm);
        return ohm with { Finish = Finish, Depth = Depth };
    }

    #endregion
}

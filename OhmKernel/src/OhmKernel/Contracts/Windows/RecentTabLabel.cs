namespace OhmKernel.Contracts;

/// The fixed words the recent-tab switcher shows and speaks. A label travels as its index
/// in `All`, so `All` is append-only. The two templates are constants because
/// they carry multiple count placeholders, as the Find bar’s position does.
public sealed class RecentTabLabel {
    #region Static Variables

    /// What assistive technologies call the switcher.
    public static readonly RecentTabLabel Panel = new(name: "panel", text: "Recent tabs");

    /// The entry’s title and position in the switcher, using the Mac’s catalog key.
    public const string Position = "%@, %lld of %lld";

    /// The entry’s title, Space name, and position across Spaces, using the Mac’s catalog key.
    public const string SpacePosition = "%@, %@, %lld of %lld";

    /// Every label, in the order their wire tags count.
    public static IReadOnlyList<RecentTabLabel> All { get; } = [Panel];

    #endregion

    #region Variables

    /// The label's stored spelling, which names it at the wire boundary.
    public string Name { get; }

    /// The English words, which are also their catalog key.
    [Localized]
    public string Text { get; }

    #endregion

    #region Constructors

    private RecentTabLabel(string name, string text) {
        Name = name;
        Text = text;
    }

    #endregion

    #region Actions - Lookup

    /// The label `name` spells, or null for one this build does not know.
    public static RecentTabLabel? Named(string? name) => All.FirstOrDefault(label => label.Name == name);

    #endregion
}

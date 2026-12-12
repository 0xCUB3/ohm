namespace OhmKernel.Contracts;

/// The fixed words tab and folder previews show and speak. A label travels as its index
/// in `All`, so `All` is append-only.
public sealed class TabPreviewLabel {
    #region Static Variables

    /// What the search field in a folder’s preview prompts.
    public static readonly TabPreviewLabel SearchTabs = new(name: "searchTabs", text: "Search Tabs");

    /// What a folder’s preview shows when the folder is empty.
    public static readonly TabPreviewLabel NoTabs = new(name: "noTabs", text: "No Tabs");

    /// Every label, in the order their wire tags count.
    public static IReadOnlyList<TabPreviewLabel> All { get; } = [SearchTabs, NoTabs];

    #endregion

    #region Variables

    /// The label's stored spelling, which names it at the wire boundary.
    public string Name { get; }

    /// The English words, which are also their catalog key.
    [Localized]
    public string Text { get; }

    #endregion

    #region Constructors

    private TabPreviewLabel(string name, string text) {
        Name = name;
        Text = text;
    }

    #endregion

    #region Actions - Lookup

    /// The label `name` spells, or null for one this build does not know.
    public static TabPreviewLabel? Named(string? name) => All.FirstOrDefault(label => label.Name == name);

    #endregion
}

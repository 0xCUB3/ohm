namespace OhmKernel.Contracts;

/// The fixed text the Space picker speaks, using the Mac's catalog keys.
/// A label travels as its index in `All`, so `All` is append-only.
public sealed class SpacePickerLabel {
    #region Static Variables

    /// The picker track's label, as OhmSpaceIconPicker speaks it.
    public static readonly SpacePickerLabel Space = new(name: "space", text: "Space");

    /// The value for a Space that opens without authentication.
    public static readonly SpacePickerLabel OpenSpace = new(name: "openSpace", text: "Open Space");

    /// The value for a Space protected by authentication.
    public static readonly SpacePickerLabel PrivateSpace = new(name: "privateSpace", text: "Private Space");

    /// The value for the selected Space if it opens without authentication.
    public static readonly SpacePickerLabel SelectedOpenSpace = new(name: "selectedOpenSpace", text: "Selected, Open Space");

    /// The value for the selected Space if it is protected by authentication.
    public static readonly SpacePickerLabel SelectedPrivateSpace = new(name: "selectedPrivateSpace", text: "Selected, Private Space");

    /// The segment's hint, as BrowserSpacePickerSegment speaks it.
    public static readonly SpacePickerLabel SelectHint = new(name: "selectHint", text: "Select this Space, or drop a tab to move it here");

    /// The overflow button that scrolls toward the next hidden Space.
    public static readonly SpacePickerLabel ShowNextSpaces = new(name: "showNextSpaces", text: "Show Next Spaces");

    /// The overflow button that scrolls toward the previous hidden Space.
    public static readonly SpacePickerLabel ShowPreviousSpaces = new(name: "showPreviousSpaces", text: "Show Previous Spaces");

    /// Every label, in the order their wire tags count.
    public static IReadOnlyList<SpacePickerLabel> All { get; } = [
        Space, OpenSpace, PrivateSpace, SelectedOpenSpace, SelectedPrivateSpace, SelectHint, ShowNextSpaces, ShowPreviousSpaces
    ];

    #endregion

    #region Variables

    /// The label's stored spelling, which names it at the wire boundary.
    public string Name { get; }

    /// The English words, which are also their catalog key.
    [Localized(AllowsFormat = true)]
    public string Text { get; }

    #endregion

    #region Constructors

    private SpacePickerLabel(string name, string text) {
        Name = name;
        Text = text;
    }

    #endregion

    #region Actions - Lookup

    /// The label `name` spells, or null for one this build does not know.
    public static SpacePickerLabel? Named(string? name) => All.FirstOrDefault(label => label.Name == name);

    #endregion
}

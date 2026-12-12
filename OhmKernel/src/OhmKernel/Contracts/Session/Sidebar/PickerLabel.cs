namespace OhmKernel.Contracts;

/// The fixed words the color and emoji pickers show and speak. A label travels as its index
/// in `All`, so `All` is append-only.
public sealed class PickerLabel {
    #region Static Variables

    /// The control for a color outside the swatches.
    public static readonly PickerLabel CustomColor = new(name: "customColor", text: "Custom Color");

    /// The emoji input’s prompt, with the Windows emoji keyboard shortcut.
    public static readonly PickerLabel EmojiPrompt = new(name: "emojiPrompt", text: "Type an emoji (Win + .)");

    /// Every label, in the order their wire tags count.
    public static IReadOnlyList<PickerLabel> All { get; } = [CustomColor, EmojiPrompt];

    #endregion

    #region Variables

    /// The label's stored spelling, which names it at the wire boundary.
    public string Name { get; }

    /// The English words, which are also their catalog key.
    [Localized]
    public string Text { get; }

    #endregion

    #region Constructors

    private PickerLabel(string name, string text) {
        Name = name;
        Text = text;
    }

    #endregion

    #region Actions - Lookup

    /// The label `name` spells, or null for one this build does not know.
    public static PickerLabel? Named(string? name) => All.FirstOrDefault(label => label.Name == name);

    #endregion
}

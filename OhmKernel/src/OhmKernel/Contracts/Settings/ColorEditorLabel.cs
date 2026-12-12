namespace OhmKernel.Contracts;

/// The words the custom color controls show and announce.
/// A label travels as its index in `All`, so `All` is append-only.
public sealed class ColorEditorLabel {
    #region Static Variables

    /// The accessible name of a numbered wheel handle.
    public static readonly ColorEditorLabel ColorNumber = new(name: "colorNumber", text: "Color %lld");

    /// The gradient angle control's title.
    public static readonly ColorEditorLabel Direction = new(name: "direction", text: "Direction");

    /// The accessible value of the gradient angle control.
    public static readonly ColorEditorLabel Degrees = new(name: "degrees", text: "%lld degrees");

    /// The slider for the chosen color's lightness.
    public static readonly ColorEditorLabel Brightness = new(name: "brightness", text: "Brightness");

    /// The slider for the background's texture strength.
    public static readonly ColorEditorLabel Texture = new(name: "texture", text: "Texture");

    public static IReadOnlyList<ColorEditorLabel> All { get; } = [
        ColorNumber, Direction, Degrees, Brightness, Texture
    ];

    #endregion

    #region Variables

    public string Name { get; }

    /// The English words, which are also their catalog key.
    [Localized(AllowsFormat = true)]
    public string Text { get; }

    #endregion

    #region Constructors

    private ColorEditorLabel(string name, string text) {
        Name = name;
        Text = text;
    }

    #endregion

    #region Actions - Lookup

    public static ColorEditorLabel? Named(string? name) => All.FirstOrDefault(label => label.Name == name);

    #endregion
}

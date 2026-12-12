namespace OhmKernel.Contracts;

/// The words the Space icon and Ohm Studio emblem editors show and announce.
/// A label travels as its index in `All`, so `All` is append-only.
public sealed class ArtworkEditorLabel {
    #region Static Variables

    /// The Space icon's symbol tab.
    public static readonly ArtworkEditorLabel Symbol = new(name: "symbol", text: "Symbol");

    /// The accessible name of the symbol picker button.
    public static readonly ArtworkEditorLabel ChooseSystemSymbol = new(name: "chooseSystemSymbol", text: "Choose SF Symbol");

    /// The accessible name of the emoji picker button.
    public static readonly ArtworkEditorLabel ChooseEmoji = new(name: "chooseEmoji", text: "Choose Emoji");

    /// The detail on the symbol picker button before a symbol is chosen.
    public static readonly ArtworkEditorLabel BrowseSymbols = new(name: "browseSymbols", text: "Browse symbols");

    /// The title of the symbol picker's popover.
    public static readonly ArtworkEditorLabel SystemSymbols = new(name: "systemSymbols", text: "SF Symbols");

    /// The detail on the emoji picker button before an emoji is chosen.
    public static readonly ArtworkEditorLabel ChooseFirstEmoji = new(name: "chooseFirstEmoji", text: "Choose an emoji");

    /// The detail on an emoji picker button that already shows an emoji.
    public static readonly ArtworkEditorLabel ChangeEmoji = new(name: "changeEmoji", text: "Change emoji");

    /// The title of the Space's emoji picker.
    public static readonly ArtworkEditorLabel SpaceIcon = new(name: "spaceIcon", text: "Space Icon");

    /// The row that chooses where an emblem comes from.
    public static readonly ArtworkEditorLabel Source = new(name: "source", text: "Source");

    /// The label and prompt for the heraldic emblem search.
    public static readonly ArtworkEditorLabel FindEmblem = new(name: "findEmblem", text: "Find an emblem");

    /// Shown when the heraldic search finds no emblems.
    public static readonly ArtworkEditorLabel NoMatchingEmblems = new(name: "noMatchingEmblems", text: "No matching emblems. Try an SF Symbol or a monogram.");

    /// The button that collapses the heraldic gallery.
    public static readonly ArtworkEditorLabel ShowFewerEmblems = new(name: "showFewerEmblems", text: "Show fewer emblems");

    /// The button that expands the heraldic gallery.
    public static readonly ArtworkEditorLabel BrowseAllEmblems = new(name: "browseAllEmblems", text: "Browse all emblems (%lld)");

    /// The accessible name and row title of the monogram field on desktop.
    public static readonly ArtworkEditorLabel Letters = new(name: "letters", text: "Letters");

    /// The prompt for an empty monogram field.
    public static readonly ArtworkEditorLabel MonogramPrompt = new(name: "monogramPrompt", text: "One or two letters");

    /// The selector for the monogram's lettering.
    public static readonly ArtworkEditorLabel LetterStyle = new(name: "letterStyle", text: "Letter style");

    /// The row that chooses the emblem's arrangement.
    public static readonly ArtworkEditorLabel Arrangement = new(name: "arrangement", text: "Arrangement");

    public static IReadOnlyList<ArtworkEditorLabel> All { get; } = [
        Symbol, ChooseSystemSymbol, ChooseEmoji, BrowseSymbols, SystemSymbols,
        ChooseFirstEmoji, ChangeEmoji, SpaceIcon, Source, FindEmblem,
        NoMatchingEmblems, ShowFewerEmblems, BrowseAllEmblems, Letters, MonogramPrompt,
        LetterStyle, Arrangement
    ];

    #endregion

    #region Variables

    public string Name { get; }

    /// The English words, which are also their catalog key.
    [Localized(AllowsFormat = true)]
    public string Text { get; }

    #endregion

    #region Constructors

    private ArtworkEditorLabel(string name, string text) {
        Name = name;
        Text = text;
    }

    #endregion

    #region Actions - Lookup

    public static ArtworkEditorLabel? Named(string? name) => All.FirstOrDefault(label => label.Name == name);

    #endregion
}

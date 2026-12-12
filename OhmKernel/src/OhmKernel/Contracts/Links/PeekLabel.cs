namespace OhmKernel.Contracts;

/// The fixed words Peek shows and speaks. A label travels as its index
/// in `All`, so `All` is append-only.
public sealed class PeekLabel {
    #region Static Variables

    /// The action that closes Peek.
    public static readonly PeekLabel Close = new(name: "close", text: "Close Peek");

    /// The close button’s help, with the Windows shortcut.
    public static readonly PeekLabel CloseHelp = new(name: "closeHelp", text: "Close Peek (Esc or Ctrl+W)");

    /// The action that keeps the page as a tab.
    public static readonly PeekLabel OpenIn = new(name: "openIn", text: "Open In…");

    /// The help for keeping the page in the named Space.
    public static readonly PeekLabel OpenInSpace = new(name: "openInSpace", text: "Open in %@");

    /// The menu that chooses where to keep the page.
    public static readonly PeekLabel ChooseDestinationSpace = new(name: "chooseDestinationSpace", text: "Choose Destination Space");

    /// The destination menu’s help.
    public static readonly PeekLabel OpenInAnotherSpace = new(name: "openInAnotherSpace", text: "Open in another Space");

    /// What assistive technologies call Peek over the page it came from.
    public static readonly PeekLabel Source = new(name: "source", text: "Peek from %@");

    /// The source of Peek while it has neither a title nor an address.
    public static readonly PeekLabel UnnamedSource = new(name: "unnamedSource", text: "page");

    /// The message shown while the named site opens.
    public static readonly PeekLabel OpeningHost = new(name: "openingHost", text: "Opening %@…");

    /// The message shown while a page without a known host opens.
    public static readonly PeekLabel OpeningPage = new(name: "openingPage", text: "Opening page…");

    /// Every label, in the order their wire tags count.
    public static IReadOnlyList<PeekLabel> All { get; } = [Close, CloseHelp, OpenIn, OpenInSpace, ChooseDestinationSpace,
        OpenInAnotherSpace, Source, UnnamedSource, OpeningHost, OpeningPage];

    #endregion

    #region Variables

    /// The label's stored spelling, which names it at the wire boundary.
    public string Name { get; }

    /// The English words, which are also their catalog key.
    [Localized(AllowsFormat = true)]
    public string Text { get; }

    #endregion

    #region Constructors

    private PeekLabel(string name, string text) {
        Name = name;
        Text = text;
    }

    #endregion

    #region Actions - Lookup

    /// The label `name` spells, or null for one this build does not know.
    public static PeekLabel? Named(string? name) => All.FirstOrDefault(label => label.Name == name);

    #endregion
}

namespace OhmKernel.Contracts;

/// A community or support page outside Ohm that About links to, as the Mac's
/// `BrowserAboutLinks` names them, each carrying its address so no interface
/// keeps a copy of its own. A link travels as its index in `All`, so `All` is
/// append-only.
public sealed class SupportLink {
    #region Static Variables

    /// The discussions where people share feedback, apart from the issues.
    public static readonly SupportLink Feedback = new(name: "feedback",
        url: "https://github.com/0xCUB3/Ohm/discussions");

    /// The issue tracker where people report problems with Ohm.
    public static readonly SupportLink Issues = new(name: "issues",
        url: "https://github.com/0xCUB3/Ohm/issues/new/choose");

    /// The public roadmap of planned Ohm work.
    public static readonly SupportLink Roadmap = new(name: "roadmap",
        url: "https://github.com/0xCUB3/ohm/issues");

    public static IReadOnlyList<SupportLink> All { get; } = [Feedback, Issues, Roadmap];

    #endregion

    #region Variables

    public string Name { get; }

    /// The page's address.
    public string Url { get; }

    #endregion

    #region Constructors

    private SupportLink(string name, string url) {
        Name = name;
        Url = url;
    }

    #endregion

    #region Actions - Lookup

    public static SupportLink? Named(string? name) => All.FirstOrDefault(link => link.Name == name);

    #endregion
}

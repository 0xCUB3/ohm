namespace OhmKernel.Contracts;

/// Why a page moved to another engine. A reason travels as its index in
/// `All`, so `All` is append-only.
public sealed class RehostReason {
    #region Static Variables

    /// The person chose another engine for the page (`RehostPage`).
    public static readonly RehostReason PersonAsked = new(name: "personAsked", keepsSite: true);

    /// The page headed to a site chosen for another engine.
    public static readonly RehostReason SiteChoice = new(name: "siteChoice");

    /// The page asked for protected media its engine cannot play, and another
    /// engine plays it through the platform. The page's site opens there from
    /// then on, and the person may move it back.
    public static readonly RehostReason ProtectedMedia = new(name: "protectedMedia");

    public static IReadOnlyList<RehostReason> All { get; } = [PersonAsked, SiteChoice, ProtectedMedia];

    #endregion

    #region Variables

    public string Name { get; }

    /// Whether a page that moved for this reason stays on its new engine
    /// while it stays on the site, whatever engine the site is chosen for.
    internal bool KeepsSite { get; }

    #endregion

    #region Constructors

    private RehostReason(string name, bool keepsSite = false) {
        Name = name;
        KeepsSite = keepsSite;
    }

    #endregion

    #region Actions - Lookup

    public static RehostReason? Named(string? name) => All.FirstOrDefault(reason => reason.Name == name);

    #endregion
}

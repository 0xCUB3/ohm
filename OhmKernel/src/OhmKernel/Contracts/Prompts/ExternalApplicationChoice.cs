namespace OhmKernel.Contracts;

/// The Mac's three answers to an unknown external-app permission.
public sealed class ExternalApplicationChoice {
    #region Static Variables

    public static readonly ExternalApplicationChoice Open = new("open", grants: true, remembers: false);
    public static readonly ExternalApplicationChoice AlwaysAllow = new("alwaysAllow", grants: true, remembers: true);
    public static readonly ExternalApplicationChoice Cancel = new("cancel", grants: false, remembers: false);

    public static IReadOnlyList<ExternalApplicationChoice> All { get; } = [Open, AlwaysAllow, Cancel];

    #endregion

    #region Variables

    public string Name { get; }
    internal bool Grants { get; }
    internal bool Remembers { get; }

    #endregion

    #region Constructors

    private ExternalApplicationChoice(string name, bool grants, bool remembers) {
        Name = name;
        Grants = grants;
        Remembers = remembers;
    }

    #endregion
}

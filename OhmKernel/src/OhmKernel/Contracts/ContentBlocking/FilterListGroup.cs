namespace OhmKernel.Contracts;

/// Where the settings list a filter list. Groups are listed in `All` order.
public sealed class FilterListGroup {
    #region Static Variables

    public static readonly FilterListGroup Ads = new(name: "ads", title: "Ads");
    public static readonly FilterListGroup Privacy = new(name: "privacy", title: "Privacy");
    public static readonly FilterListGroup Security = new(name: "security", title: "Security");
    public static readonly FilterListGroup Annoyances = new(name: "annoyances", title: "Annoyances");
    public static readonly FilterListGroup Regional = new(name: "regional", title: "Regional");
    public static readonly FilterListGroup Multipurpose = new(name: "multipurpose", title: "Multipurpose");
    public static readonly FilterListGroup Experimental = new(name: "experimental", title: "Experimental");
    /// Where a list the person added goes until they put it elsewhere.
    public static readonly FilterListGroup Custom = new(name: "custom", title: "Custom");

    public static IReadOnlyList<FilterListGroup> All { get; } =
        [Ads, Privacy, Security, Annoyances, Regional, Multipurpose, Experimental, Custom];

    #endregion

    #region Variables

    public string Name { get; }

    [Localized]
    public string Title { get; }

    #endregion

    #region Constructors

    private FilterListGroup(string name, string title) {
        Name = name;
        Title = title;
    }

    #endregion

    #region Actions - Lookup

    public static FilterListGroup? Named(string? name) => All.FirstOrDefault(group => group.Name == name);

    #endregion
}

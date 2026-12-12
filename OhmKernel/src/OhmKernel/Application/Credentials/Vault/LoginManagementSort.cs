namespace OhmKernel.Application;

/// The sort orders of BrowserPasswordSettingsPane.
internal sealed class LoginManagementSort {
    #region Static Variables

    private static readonly LoginManagementSort Name = new("name", (_, _) => 0);
    private static readonly LoginManagementSort Site = new("site", (first, second) =>
        StringComparer.CurrentCultureIgnoreCase.Compare(first.Origin.Host, second.Origin.Host));
    private static readonly LoginManagementSort LastUsed = new("lastUsed", (first, second) =>
        Nullable.Compare(second.LastUsedAt, first.LastUsedAt));
    private static readonly LoginManagementSort Changed = new("changed", (first, second) =>
        (second.PasswordChangedAt ?? second.UpdatedAt).CompareTo(first.PasswordChangedAt ?? first.UpdatedAt));

    private static readonly LoginManagementSort[] All = [Name, Site, LastUsed, Changed];

    #endregion

    #region Variables

    private readonly string name;
    internal Comparison<LoginVaultDescriptor> Compare { get; }

    #endregion

    #region Constructors

    private LoginManagementSort(string name, Comparison<LoginVaultDescriptor> compare) {
        this.name = name;
        Compare = compare;
    }

    #endregion

    #region Actions - Lookup

    internal static LoginManagementSort Named(string name) => All.FirstOrDefault(sort => sort.name == name) ?? Name;

    #endregion
}

namespace OhmKernel.Contracts;

/// Where a `SettingsDestination` sits in Settings: in the leading sidebar list,
/// in the trailing list after Spaces, on each Space's settings page, or reached
/// from a parent destination's page. A placement travels as its index in `All`,
/// so `All` is append-only.
public sealed class SettingsSidebarPlacement {
    #region Static Variables

    /// Appears in the leading sidebar destination list on every platform.
    public static readonly SettingsSidebarPlacement Leading = new(name: "leading",
        listsInLeading: _ => true, listsInTrailing: _ => false);

    /// Appears in the trailing sidebar list after Spaces on platforms that list
    /// Spaces in the sidebar, and in the single destination list otherwise.
    public static readonly SettingsSidebarPlacement Trailing = new(name: "trailing",
        listsInLeading: platform => !platform.ListsSpacesInSettings,
        listsInTrailing: platform => platform.ListsSpacesInSettings);

    /// Hosted on each Space's settings page on platforms that list Spaces in
    /// the sidebar, and in the single destination list otherwise.
    public static readonly SettingsSidebarPlacement SpacePage = new(name: "spacePage",
        listsInLeading: platform => !platform.ListsSpacesInSettings, listsInTrailing: _ => false);

    /// Reached from its parent destination's page rather than a sidebar row.
    public static readonly SettingsSidebarPlacement Subpage = new(name: "subpage",
        listsInLeading: _ => false, listsInTrailing: _ => false);

    public static IReadOnlyList<SettingsSidebarPlacement> All { get; } = [Leading, Trailing, SpacePage, Subpage];

    #endregion

    #region Variables

    public string Name { get; }

    private readonly Func<DevicePlatform, bool> listsInLeading;
    private readonly Func<DevicePlatform, bool> listsInTrailing;

    #endregion

    #region Constructors

    private SettingsSidebarPlacement(string name, Func<DevicePlatform, bool> listsInLeading,
        Func<DevicePlatform, bool> listsInTrailing) {
        Name = name;
        this.listsInLeading = listsInLeading;
        this.listsInTrailing = listsInTrailing;
    }

    #endregion

    #region Actions - Lookup

    public static SettingsSidebarPlacement? Named(string? name) =>
        All.FirstOrDefault(placement => placement.Name == name);

    #endregion

    #region Actions - Sidebar

    /// Whether a destination with this placement appears in the leading sidebar
    /// list on `platform`.
    public bool ListsInLeading(DevicePlatform platform) {
        ArgumentNullException.ThrowIfNull(platform);
        return listsInLeading(platform);
    }

    /// Whether a destination with this placement appears in the trailing
    /// sidebar list after Spaces on `platform`.
    public bool ListsInTrailing(DevicePlatform platform) {
        ArgumentNullException.ThrowIfNull(platform);
        return listsInTrailing(platform);
    }

    #endregion
}

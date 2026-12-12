namespace OhmKernel.Contracts;

/// One list of rows a Space's sidebar shows together: the top level of
/// <see cref="Section"/> when <see cref="FolderId"/> is null, or else the inside of that
/// folder, which lives in <see cref="Section"/>. A list holds its rows whether or not its
/// folder or section is collapsed.
public sealed record SidebarList(TabPlacement Section, Guid? FolderId, IReadOnlyList<SidebarRow> Rows) {
    #region Variables

    /// Collections are owned when constructed or replaced on a copy.
    public IReadOnlyList<SidebarRow> Rows {
        get;
        init => field = [.. value];
    } = [.. Rows];

    /// How many tabs the list holds: each tab row's tab and every member of a
    /// split row, and the tabs of the folders it holds, however deep. The
    /// outline counts them as it builds its lists.
    [Resolved]
    public int TabCount => DescendantTabCount;

    /// The count `TabCount` publishes, set by `SidebarOutline.Of`.
    internal int DescendantTabCount { get; init; }

    #endregion

    #region Actions - Equality

    public bool Equals(SidebarList? other) => other is not null
        && Section == other.Section
        && FolderId == other.FolderId
        && DescendantTabCount == other.DescendantTabCount
        && Rows.SequenceEqual(other.Rows);

    public override int GetHashCode() => HashCode.Combine(Section, FolderId, Rows.Count, DescendantTabCount);

    #endregion
}

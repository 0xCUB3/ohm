using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The filter menu of the `Surface` list of the Space `SpaceId`, as the Mac's
/// `BrowserUtilityFilterMenu` lays it out: the surface's filters, the one the
/// list shows (`Filter`, normalized for the surface) checked, then the
/// destructive row the surface appends, such as History's "Clear History". A
/// locked Space answers no rows.
public sealed record UtilityFilterMenu(Guid WorkspaceId, Guid WindowId, Guid SpaceId, UtilitySurface Surface, UtilityFilter Filter)
    : Query<MenuAnswer> {
    #region Actions - Answering

    internal override MenuAnswer Answer(OhmApp app) {
        if (MenuSpace.Unlocked(app, WorkspaceId, WindowId, SpaceId) is not { } scope) return new([]);
        var current = Surface.NormalizeFilter(Filter);
        return new MenuBuilder()
            .Add(Surface.Filters.Select(filter => filter.Row(scope, Surface, current)))
            .Separator()
            .Add(Surface.ClearHistoryRow(scope))
            .Build();
    }

    #endregion
}

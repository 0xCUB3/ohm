using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The usual site permission choices, with each commit bound to the panel's document.
public sealed record SiteControlsPermissionMenu(SiteControlTarget Target, SitePermission Permission) : Query<MenuAnswer> {
    #region Actions - Answering

    /// Uses the existing menu's choices and gives each the same page guard.
    internal override MenuAnswer Answer(OhmApp app) {
        if (Target.Origin is not { } origin || Target.Current(app) is null) return new(Rows: []);
        var menu = new SitePermissionMenu(SpaceId: Target.SpaceId, Origin: origin, Permission: Permission).Answer(app);
        return new(Rows: [.. menu.Rows.Select(Scope)]);
    }

    /// Attaches the document to a choice while retaining the existing row.
    private MenuRow Scope(MenuRow row) => row is MenuActionRow { Choice: SitePermissionChoice choice } action
        ? action with { Choice = new SiteControlPermissionChoice(Target: Target, Choice: choice) }
        : row;

    #endregion
}

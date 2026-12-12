using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// A row of the existing site permission menu scoped to the document it was offered for.
public sealed record SiteControlPermissionChoice(SiteControlTarget Target, SitePermissionChoice Choice) : MenuChoice {
    #region Actions - Choosing

    /// Validates the page against the choosing window and the menu's captured site before applying the choice.
    internal override void Perform(MenuTurn turn) {
        if (turn.WindowId != Target.WindowId || Choice.SpaceId != Target.SpaceId || Choice.Origin != Target.Origin
            || Choice.Detail is not null || !Choice.Permission.Platforms.Contains(turn.App.Device.Platform))
            throw new Rejected(new UnknownPage(Target.PageId));
        Target.Require(turn.App);
        var menu = new SitePermissionMenu(SpaceId: Choice.SpaceId, Origin: Choice.Origin, Permission: Choice.Permission).Answer(turn.App);
        if (!menu.Rows.OfType<MenuActionRow>().Any(row => row.IsEnabled && row.Choice == Choice))
            throw new Rejected(new UnknownPage(Target.PageId));
        Choice.Perform(turn);
    }

    #endregion
}

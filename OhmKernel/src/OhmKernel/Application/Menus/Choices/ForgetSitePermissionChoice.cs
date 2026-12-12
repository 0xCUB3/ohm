using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Forgetting the saved choice `RecordId`, chosen from its row in Settings,
/// so the site asks again, or follows the app's settings again.
public sealed record ForgetSitePermissionChoice(Guid RecordId) : MenuChoice {
    #region Actions - Menus

    /// The row that forgets `record`, titled as what the site goes back to.
    internal static MenuRow Row(SitePermissionRecordState record) => new MenuActionRow(
        (record.Permission.FollowsAppSettings ? MenuLabel.UseAppSettings : MenuLabel.AskAgain).Plain(),
        new SymbolMenuIcon("arrow.counterclockwise"), new ForgetSitePermissionChoice(record.Id), IsDestructive: true);

    #endregion

    #region Actions - Choosing

    internal override void Perform(MenuTurn turn) => turn.Commit(new ResetSitePermission(RecordId));

    #endregion
}

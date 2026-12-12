using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Removing the data the site `Site` keeps in the profile `ProfileId`,
/// chosen from its row in a Space's privacy settings, as the Mac's
/// `BrowserWebsiteDataList.remove` removes it: every kind of data that clears
/// by site.
public sealed record WebsiteDataChoice(Guid ProfileId, bool Ephemeral, string Site) : MenuChoice {
    #region Actions - Choosing

    internal override void Perform(MenuTurn turn) {
        if (string.IsNullOrWhiteSpace(Site)) return;
        turn.Commit(new DeleteSiteData(turn.App.Ids.Next(), ProfileId, Ephemeral, [Site],
            [.. BrowsingDataCategory.All.Where(category => category.ClearsBySite)]));
    }

    #endregion
}

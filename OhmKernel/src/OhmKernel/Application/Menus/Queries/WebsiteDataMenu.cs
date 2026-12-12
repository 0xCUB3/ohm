using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The menu of a site's row in a Space's stored website data, as the Mac's
/// `BrowserWebsiteDataRow` lays it out: removing what the site keeps in the
/// profile `ProfileId`, private when `Ephemeral`. The list the row belongs to
/// lists the sites again once the deletion it starts is done.
public sealed record WebsiteDataMenu(Guid ProfileId, bool Ephemeral, string Site) : Query<MenuAnswer> {
    #region Actions - Answering

    internal override MenuAnswer Answer(OhmApp app) => string.IsNullOrWhiteSpace(Site)
        ? new([])
        : new MenuBuilder()
            .Add(new MenuActionRow(MenuLabel.Remove.Plain(), new SymbolMenuIcon("trash"),
                new WebsiteDataChoice(ProfileId, Ephemeral, Site), IsDestructive: true))
            .Build();

    #endregion
}

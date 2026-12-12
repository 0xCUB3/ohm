using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// A row that lists the window's Spaces, those not being deleted, in order,
/// each of which opens `tab` of its own page, as the Mac's Privacy page leads
/// to each Space's Privacy: its name and ohm, and the accessibility
/// identifier the Mac's row ships with, which spells the Space's identifier
/// as Swift does, in capitals. The tab is read when the row is answered, not
/// when the page is made, since a destination's page is made while
/// `SettingsDestination` is still starting and the tabs name destinations.
internal sealed class SpaceLinksRowDescription : SettingsRowDescription {
    #region Variables

    private readonly Func<SettingsSpaceTab> tab;

    #endregion

    #region Constructors

    internal SpaceLinksRowDescription(SettingsItem item, Func<SettingsSpaceTab> tab, Func<SettingsPageContext, bool>? offered = null)
        : base(item, offered, enabled: null) {
        this.tab = tab;
    }

    #endregion

    #region Actions - Answering

    protected override SettingsControl Control(SettingsPageContext context) {
        var opened = tab();
        return new SettingsSpaceLinksControl([
            .. context.Spaces.Select(space => new SettingsSpaceLink(space.Id, new SettingsLiteralText(space.Settings.Name), space.MenuIcon,
                opened, $"settings-space-{opened.Name}-{space.Id.ToString().ToUpperInvariant()}"))
        ]);
    }

    #endregion
}

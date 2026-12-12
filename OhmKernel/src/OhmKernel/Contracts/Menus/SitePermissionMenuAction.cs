using OhmKernel.Application;

namespace OhmKernel.Contracts;

#region Types

/// What a site permission's menu decides: a capability of a site in a Space,
/// narrowed by `Detail` where the site asks for it more than one way.
internal sealed record SitePermissionMenuSubject(Guid SpaceId, SiteOrigin Origin, SitePermission Permission, string? Detail);

#endregion

/// A row that decides what a site may use in a Space, as the Mac's
/// `SiteControlsPermissionsPage` and `BrowserSitePermissionRecordRow` offer
/// it: back to Ask, allowed, or blocked. The system asks each time for some
/// capabilities, so nothing allows a site ahead of that question. `All` is
/// append-only, since a row travels as its index.
public sealed class SitePermissionMenuAction {
    #region Static Variables

    /// Returns the capability to Ask, titled as the capability names that
    /// choice, such as "Default (Block)" for automatic pop-ups.
    public static readonly SitePermissionMenuAction Ask = new(name: "ask", MenuLabel.Ask, symbol: "questionmark.circle",
        SitePermissionDecision.Ask, offers: _ => true, title: subject => new MenuSitePermissionAskTitle(subject.Permission));

    public static readonly SitePermissionMenuAction Allow = new(name: "allow", MenuLabel.Allow, symbol: "checkmark.circle",
        SitePermissionDecision.GrantPersistently, offers: subject => !subject.Permission.IsAskedBySystem && !subject.Permission.FollowsAppSettings,
        title: _ => MenuLabel.Allow.Plain());

    public static readonly SitePermissionMenuAction Block = new(name: "block", MenuLabel.Block, symbol: "nosign",
        SitePermissionDecision.DenyPersistently, offers: _ => true, title: _ => MenuLabel.Block.Plain());

    public static IReadOnlyList<SitePermissionMenuAction> All { get; } = [Ask, Allow, Block];

    #endregion

    #region Variables

    /// The row's stable name.
    public string Name { get; }

    /// What the row is called, where the capability does not name the choice
    /// itself.
    public MenuLabel Label { get; }

    /// The SF Symbol beside the row.
    public string Symbol { get; }

    /// The decision choosing the row records.
    public SitePermissionDecision Decision { get; }

    /// Whether the capability's menu holds the row.
    private readonly Func<SitePermissionMenuSubject, bool> offers;

    /// The row's title for the capability.
    private readonly Func<SitePermissionMenuSubject, MenuTitle> title;

    #endregion

    #region Constructors

    private SitePermissionMenuAction(string name, MenuLabel label, string symbol, SitePermissionDecision decision,
        Func<SitePermissionMenuSubject, bool> offers, Func<SitePermissionMenuSubject, MenuTitle> title) {
        Name = name;
        Label = label;
        Symbol = symbol;
        Decision = decision;
        this.offers = offers;
        this.title = title;
    }

    #endregion

    #region Actions - Lookup

    public static SitePermissionMenuAction? Named(string? name) => All.FirstOrDefault(action => action.Name == name);

    #endregion

    #region Actions - Menus

    /// The row for `subject`, or null when its menu does not hold it.
    internal MenuRow? Row(SitePermissionMenuSubject subject) => offers(subject)
        ? new MenuActionRow(title(subject), new SymbolMenuIcon(Symbol),
            new SitePermissionChoice(subject.SpaceId, subject.Origin, subject.Permission, subject.Detail, this))
        : null;

    /// Records the row's decision, when `subject`'s menu still holds it.
    internal void Run(SitePermissionMenuSubject subject, MenuTurn turn) {
        if (offers(subject))
            turn.Commit(new DecideSitePermission(subject.SpaceId, subject.Origin, subject.Permission, subject.Detail, Decision));
    }

    #endregion
}

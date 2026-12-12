namespace OhmKernel.Contracts;

/// The one blocked-popup indication a document may show. A status travels as
/// its index in `All`, so `All` is append-only.
public sealed class BlockedPopupStatus {
    #region Static Variables

    public static readonly BlockedPopupStatus Blocked = new(name: "blocked", symbol: "macwindow.badge.plus", offersAllow: true,
        heading: "Pop-up blocked", triggerTitle: "Pop-up blocked for %@", panelSymbol: "macwindow.on.rectangle", guidance: "Automatic pop-ups are blocked. Allow them for this site, then retry the action on the page.");
    public static readonly BlockedPopupStatus AllowedAwaitingRetry = new(name: "allowedAwaitingRetry", symbol: "checkmark.circle",
        offersAllow: false, heading: "Pop-ups allowed", triggerTitle: "Pop-ups allowed for %@", panelSymbol: "checkmark.circle",
        retryGuidance: "Retry the action on the page.", guidance: "Retry the action on the page. Ohm did not reopen the blocked pop-up.");

    public static IReadOnlyList<BlockedPopupStatus> All { get; } = [Blocked, AllowedAwaitingRetry];

    #endregion

    #region Variables

    public string Name { get; }

    /// The SF Symbol the site control shows for the indication.
    public string Symbol { get; }

    /// What the site control tells the person to do.
    [Localized]
    public string Guidance { get; }

    /// The title of the waiting item in Site Controls.
    [Localized]
    public string Heading { get; }

    /// The address button's title for the site this indication belongs to.
    [Localized]
    public string TriggerTitle { get; }

    /// The follow-up after this site was allowed.
    [Localized]
    public string? RetryGuidance { get; }

    /// The symbol the waiting item uses.
    public string PanelSymbol { get; }

    /// The indication offers to allow automatic pop-ups for the site.
    public bool OffersAllow { get; }

    #endregion

    #region Constructors

    private BlockedPopupStatus(string name, string symbol, bool offersAllow, string heading, string triggerTitle,
        string panelSymbol, string guidance,
        string? retryGuidance = null) {
        Name = name;
        Symbol = symbol;
        OffersAllow = offersAllow;
        Guidance = guidance;
        Heading = heading;
        TriggerTitle = triggerTitle;
        PanelSymbol = panelSymbol;
        RetryGuidance = retryGuidance;
    }

    #endregion

    #region Actions - Lookup

    public static BlockedPopupStatus? Named(string? name) => All.FirstOrDefault(status => status.Name == name);

    #endregion
}

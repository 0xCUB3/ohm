using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The words for one current-document blocked-pop-up indication.
public sealed record PopupPresentation(BlockedPopupStatus Status, SiteOrigin Origin) : StandaloneQuery<BlockedPopupNotice> {
    #region Actions - Answering

    /// Supplies the waiting row and the name of the trigger that opens it.
    internal override BlockedPopupNotice Answer(StandaloneContext context) {
        var host = SiteControlDisplayText.FromHost(Origin.Host);
        var title = new SiteControlPopupTitle(Status: Status);
        return new(
            Title: title,
            Guidance: Status.OffersAllow ? new SettingsLiteralText(Text: host) : new SiteControlPopupGuidance(Status: Status),
            TriggerTitle: new SiteControlNestedText(Label: SiteControlLabel.NoticeAndControls, Argument: new SiteControlPopupTriggerText(Status: Status, Host: host)),
            AllowTitle: Status.OffersAllow ? new SiteControlLabelText(Label: SiteControlLabel.Allow) : null,
            AllowAccessibilityTitle: Status.OffersAllow ? new SiteControlNamedText(Label: SiteControlLabel.AllowPopups, Argument: host) : null,
            AllowHint: Status.OffersAllow ? new SiteControlLabelText(Label: SiteControlLabel.AllowPopupsHint) : null,
            Symbol: Status.PanelSymbol);
    }

    #endregion
}

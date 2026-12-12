namespace OhmKernel.Contracts;

/// The row and leading address control for the same connection.
public sealed record SiteConnectionReading(string? OriginName, SettingsText Title, SettingsText? Detail,
    string Symbol, StatusTone? Tone, SettingsText AddressTitle, string AddressSymbol, bool IsHazardous,
    SettingsText? ReviewTitle) {
    #region Actions - Classifying

    /// Reads the same connection and certificate facts for both controls.
    internal static SiteConnectionReading Classify(PageSecurity? security, SiteOrigin? origin, bool hasCertificate) {
        var originName = origin is { } site ? SiteControlDisplayText.FromOrigin(site) : null;
        if (security is null) {
            var unavailable = new SiteControlLabelText(Label: SiteControlLabel.ConnectionUnconfirmed);
            return new(OriginName: originName, Title: unavailable, Detail: null, Symbol: "lock", Tone: null,
                AddressTitle: unavailable, AddressSymbol: "lock", IsHazardous: false, ReviewTitle: null);
        }

        bool unconfirmed = security.IsSecure && !hasCertificate && origin is { } siteOrigin
            && WebScheme.Named(siteOrigin.Scheme)?.IsSecure == true;
        SettingsText title = unconfirmed ? new SiteControlLabelText(SiteControlLabel.ConnectionUnconfirmed)
            : new SiteControlSecurityTitle(Security: security);
        var addressLabel = unconfirmed ? SiteControlLabel.ConnectionUnconfirmed
            : !security.IsSecure ? SiteControlLabel.ConnectionNotSecure
            : hasCertificate ? SiteControlLabel.ReviewCertificate : SiteControlLabel.ConnectionSecure;
        return new(
            OriginName: originName,
            Title: title,
            Detail: security.Detail is null ? null : new SiteControlSecurityDetail(Security: security),
            Symbol: unconfirmed ? "lock" : security.Symbol,
            Tone: unconfirmed ? null : security.IsSecure ? StatusTone.Success : security.IsHazardous ? StatusTone.Danger : StatusTone.Warning,
            AddressTitle: new SiteControlLabelText(Label: addressLabel),
            AddressSymbol: unconfirmed ? "lock" : security.IsSecure ? "lock.fill" : "lock.open.fill",
            IsHazardous: !unconfirmed && !security.IsSecure,
            ReviewTitle: security.IsSecure && hasCertificate ? new SiteControlLabelText(Label: SiteControlLabel.ReviewCertificate) : null);
    }

    #endregion
}

namespace OhmKernel.Contracts;

/// Where an extension may read and change websites: on every site it asks for,
/// or, with `OnlyOnSites`, on `Sites` alone. A site is a host, or a domain with
/// its subdomains, spelled `*.example.com`. Every engine that runs the
/// extension keeps the same access.
public sealed record ExtensionSiteAccess(bool OnlyOnSites, IReadOnlyList<string> Sites) {
    #region Static Variables

    /// Every site the extension asks for.
    public static readonly ExtensionSiteAccess Everywhere = new(OnlyOnSites: false, []);

    /// The most sites an extension keeps, which bounds what a report stores.
    internal const int MaximumSites = 512;

    #endregion

    #region Actions - Spelling

    /// This access as every engine and the store spell it: hosts in lowercase,
    /// each once and in order, and none named where every site is allowed.
    internal ExtensionSiteAccess Canonical() => !OnlyOnSites ? Everywhere : new(OnlyOnSites: true, [.. Sites
        .Select(site => site.Trim().TrimEnd('.').ToLowerInvariant())
        .Where(IsSite)
        .Distinct(StringComparer.Ordinal)
        .Order(StringComparer.Ordinal)
        .Take(MaximumSites)]);

    /// Whether `site` is a host, or a domain with its subdomains.
    private static bool IsSite(string site) {
        string host = site.StartsWith("*.", StringComparison.Ordinal) ? site[2..] : site;
        return host.Length is > 0 and <= SiteOrigin.MaximumHostLength
            && Uri.CheckHostName(host.Trim('[', ']')) != UriHostNameType.Unknown;
    }

    #endregion

    #region Actions - Meeting

    /// The access two engines that each kept the extension on their own meet
    /// at: every site only where both allow every site, and otherwise the
    /// sites the person allowed it in either.
    internal static ExtensionSiteAccess? Met(ExtensionSiteAccess? first, ExtensionSiteAccess? second) =>
        first is null ? second : second is null ? first
        : !first.OnlyOnSites && !second.OnlyOnSites ? Everywhere
        : new ExtensionSiteAccess(OnlyOnSites: true, [.. first.Sites, .. second.Sites]).Canonical();

    #endregion

    #region Actions - Equality

    public bool Equals(ExtensionSiteAccess? other) =>
        other is not null && OnlyOnSites == other.OnlyOnSites && Sites.SequenceEqual(other.Sites, StringComparer.Ordinal);

    public override int GetHashCode() => HashCode.Combine(OnlyOnSites, Sites.Count);

    #endregion
}

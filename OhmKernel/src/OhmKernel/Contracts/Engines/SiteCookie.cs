namespace OhmKernel.Contracts;

/// One cookie as an engine keeps it, which another engine keeps the same way.
/// `Domain` has no leading dot; `HostOnly` says only that host gets it, not its
/// subdomains. One without `Expires` goes when its engine quits. `Partition` is
/// the site it is partitioned under, such as `https://example.com`, or null.
/// It crosses the core only between two engines, and never prints its value.
public sealed record SiteCookie(string Name, string Value, string Domain, bool HostOnly, string Path, DateTimeOffset? Expires,
    bool Secure, bool HttpOnly, CookieSameSite SameSite, string? Partition) {
    #region Variables

    /// What makes it the same cookie in another engine, whatever it holds.
    internal (string, string, bool, string, string?) Identity => (Name, Domain.ToLowerInvariant(), HostOnly, Path, Partition);

    #endregion

    #region Actions - Matching

    /// Whether a request to `host` carries it, whatever its path.
    internal bool Reaches(string host) => Partition is null
        && (string.Equals(host, Domain, StringComparison.OrdinalIgnoreCase)
            || !HostOnly && host.EndsWith("." + Domain, StringComparison.OrdinalIgnoreCase));

    /// The cookie as an engine that holds `held` keeps it. WebKit names no
    /// difference between one for every request and one whose site did not say,
    /// so a cookie that comes back from it keeps what the engine knew.
    internal SiteCookie Over(IReadOnlyList<SiteCookie> held) => SameSite == CookieSameSite.None
        && held.Any(cookie => cookie.SameSite == CookieSameSite.Unspecified && cookie.Identity == Identity)
            ? this with { SameSite = CookieSameSite.Unspecified } : this;

    #endregion

    #region Actions - Printing

    /// A record prints every value it holds, and a log must never hold this one.
    public override string ToString() => $"SiteCookie {{ Domain = {Domain} }}";

    #endregion
}

/// Which requests from other sites carry a cookie.
public enum CookieSameSite {
    /// The site did not say, so the engine's own default holds.
    Unspecified,

    /// Every request.
    None,

    /// Only a person's own move to the site.
    Lax,

    /// None.
    Strict
}

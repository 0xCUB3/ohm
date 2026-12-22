using OhmKernel.Contracts;
using OhmKernel.Domain;

namespace OhmKernel.Application;

/// A site a page heads to, with the hosts that keep the sign-in for it when
/// that is another site: YouTube's is Google's, which it asks again as its own
/// cookies expire.
internal sealed class SignInSite {
    #region Static Variables

    /// The sites that share their company's sign-in, and the hosts that keep it.
    private static readonly (SiteDomain[] Sites, string[] Hosts)[] Shared = [
        (Domains("youtube.com"), ["accounts.google.com"]),
        (Domains("office.com", "microsoft.com", "cloud.microsoft", "microsoft365.com", "sharepoint.com", "outlook.com", "live.com",
            "azure.com", "bing.com", "xbox.com"), ["login.microsoftonline.com", "login.live.com"]),
        (Domains("atlassian.net", "bitbucket.org", "trello.com"), ["id.atlassian.com"]),
        (Domains("icloud.com"), ["idmsa.apple.com"])
    ];

    #endregion

    #region Variables

    public string Url { get; }
    public string Host { get; }
    public IReadOnlyList<string> SignInHosts { get; }

    #endregion

    #region Constructors

    private SignInSite(string url, string host) {
        Url = url;
        Host = host;
        SignInHosts = [.. Shared.Where(shared => shared.Sites.Any(site => site.Holds(host))).SelectMany(shared => shared.Hosts)
            .Where(signIn => signIn != host)];
    }

    /// The site `url` belongs to, or null for an address no website has.
    public static SignInSite? Of(string? url) =>
        url is not null && new WebAddress(url).Origin is { } origin ? new(url, origin.Host.ToLowerInvariant()) : null;

    #endregion

    #region Actions - Cookies

    /// Whether `cookie` is one of a sign-in host's rather than the site's own.
    public bool SignsInElsewhere(SiteCookie cookie) => SignInHosts.Any(cookie.Reaches);

    private static SiteDomain[] Domains(params string[] names) => [.. names.Select(name => new SiteDomain(name))];

    #endregion
}

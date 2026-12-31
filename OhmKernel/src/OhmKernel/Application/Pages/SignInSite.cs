using OhmKernel.Contracts;
using OhmKernel.Domain;

namespace OhmKernel.Application;

/// A site a page heads to, with the hosts that keep the sign-in for it when
/// that is another site: YouTube's is Google's, which it asks again as its own
/// cookies expire.
internal sealed class SignInSite {
    #region Static Variables

    /// The sites that share their company's sign-in, the hosts that keep it,
    /// and the cookie only someone signed in has there, where one is known.
    /// YouTube gives every visitor cookies only the server reads.
    private static readonly (SiteDomain[] Sites, string[] Hosts, string? Session)[] Shared = [
        (Domains("youtube.com"), ["accounts.google.com"], "SID"),
        (Domains("office.com", "microsoft.com", "cloud.microsoft", "microsoft365.com", "sharepoint.com", "outlook.com", "live.com",
            "azure.com", "bing.com", "xbox.com"), ["login.microsoftonline.com", "login.live.com"], null),
        (Domains("atlassian.net", "bitbucket.org", "trello.com"), ["id.atlassian.com"], null),
        (Domains("icloud.com"), ["idmsa.apple.com"], null)
    ];

    #endregion

    #region Variables

    public string Url { get; }
    public string Host { get; }
    public IReadOnlyList<string> SignInHosts { get; }
    private readonly string? session;

    #endregion

    #region Constructors

    private SignInSite(string url, string host) {
        Url = url;
        Host = host;
        var sharing = Shared.Where(shared => shared.Sites.Any(site => site.Holds(host))).ToArray();
        SignInHosts = [.. sharing.SelectMany(shared => shared.Hosts).Where(signIn => signIn != host)];
        session = sharing.Select(shared => shared.Session).FirstOrDefault();
    }

    /// The site `url` belongs to, or null for an address no website has.
    public static SignInSite? Of(string? url) =>
        url is not null && new WebAddress(url).Origin is { } origin ? new(url, origin.Host.ToLowerInvariant()) : null;

    #endregion

    #region Actions - Cookies

    /// Whether `cookie` is one of a sign-in host's rather than the site's own.
    public bool SignsInElsewhere(SiteCookie cookie) => SignInHosts.Any(cookie.Reaches);

    /// Whether `cookie` can show that someone is signed in: the site's session
    /// cookie where it is known, or else any cookie only the server reads.
    public bool ShowsSignIn(SiteCookie cookie) => session is null ? cookie.HttpOnly : cookie.Name == session;

    private static SiteDomain[] Domains(params string[] names) => [.. names.Select(name => new SiteDomain(name))];

    #endregion
}

using OhmKernel.Contracts;
using OhmKernel.Domain;

namespace OhmKernel.Application;

/// A site a page heads to, with the hosts that keep the sign-in for it when
/// that is another site: YouTube's is Google's, which it asks again as its own
/// cookies expire.
internal sealed class SignInSite {
    #region Static Variables

    /// The sites that share their company's sign-in, the hosts that keep it,
    /// and the cookies only someone signed in has there, where they are known.
    /// YouTube gives every visitor cookies only the server reads.
    private static readonly (SiteDomain[] Sites, string[] Hosts, string[] Session)[] Shared = [
        (Domains("youtube.com"), ["accounts.google.com"],
            ["SID", "__Secure-1PSID", "__Secure-3PSID", "LOGIN_INFO", "SAPISID", "__Secure-1PAPISID", "__Secure-3PAPISID"]),
        (Domains("office.com", "microsoft.com", "cloud.microsoft", "microsoft365.com", "sharepoint.com", "outlook.com", "live.com",
            "azure.com", "bing.com", "xbox.com"), ["login.microsoftonline.com", "login.live.com"], []),
        (Domains("atlassian.net", "bitbucket.org", "trello.com"), ["id.atlassian.com"], []),
        (Domains("icloud.com"), ["idmsa.apple.com"], [])
    ];

    #endregion

    #region Variables

    public string Url { get; }
    public string Host { get; }
    public IReadOnlyList<string> SignInHosts { get; }
    private readonly IReadOnlyList<string> session;

    #endregion

    #region Constructors

    private SignInSite(string url, string host) {
        Url = url;
        Host = host;
        var sharing = Shared.Where(shared => shared.Sites.Any(site => site.Holds(host))).ToArray();
        SignInHosts = [.. sharing.SelectMany(shared => shared.Hosts).Where(signIn => signIn != host)];
        session = [.. sharing.SelectMany(shared => shared.Session)];
    }

    /// The site `url` belongs to, or null for an address no website has.
    public static SignInSite? Of(string? url) =>
        url is not null && new WebAddress(url).Origin is { } origin ? new(url, origin.Host.ToLowerInvariant()) : null;

    #endregion

    #region Actions - Cookies

    /// Whether `cookie` is one of a sign-in host's rather than the site's own.
    public bool SignsInElsewhere(SiteCookie cookie) => SignInHosts.Any(cookie.Reaches);

    /// Whether someone is signed in with `cookies` and not with `others`. Where
    /// the site's session cookies are known, any one of them shows it. A cookie
    /// only the server reads shows it anywhere else, so `cookies` must hold one
    /// that `others` lack, and lack none of theirs.
    public bool SignsInOnlyWith(IReadOnlyList<SiteCookie> cookies, IReadOnlyList<SiteCookie> others) {
        if (session.Count > 0) return cookies.Any(IsSession) && !others.Any(IsSession);
        return Secrets(others).IsProperSubsetOf(Secrets(cookies));
    }

    /// Whether the site or a sign-in host gets `cookie` as a session: one a
    /// site keeps partitioned under it is a third party's, and an empty one
    /// is a session that ended.
    private bool IsSession(SiteCookie cookie) =>
        session.Contains(cookie.Name) && cookie.Value.Length > 0 && (cookie.Reaches(Host) || SignsInElsewhere(cookie));

    private static HashSet<(string, string, bool, string, string?)> Secrets(IReadOnlyList<SiteCookie> cookies) =>
        [.. cookies.Where(cookie => cookie.HttpOnly).Select(cookie => cookie.Identity)];

    private static SiteDomain[] Domains(params string[] names) => [.. names.Select(name => new SiteDomain(name))];

    #endregion
}

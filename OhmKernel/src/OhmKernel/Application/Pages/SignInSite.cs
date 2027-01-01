using OhmKernel.Contracts;
using OhmKernel.Domain;

namespace OhmKernel.Application;

/// A site a page heads to, with the hosts that keep the sign-in for it when
/// that is another site: YouTube's is Google's, which it asks again as its own
/// cookies expire. It tells which cookies show that someone is signed in there.
internal sealed class SignInSite {
    #region Static Variables

    /// The sites that share their company's sign-in, the hosts that keep it,
    /// and the cookies only someone signed in has there, where they are known.
    /// YouTube, Google and X give every visitor cookies only the server reads,
    /// and X's old address sends a page on to its new one.
    private static readonly (SiteDomain[] Sites, string[] Hosts, string[] Session)[] Shared = [
        (Domains("youtube.com", "google.com"), ["accounts.google.com"],
            ["SID", "__Secure-1PSID", "__Secure-3PSID", "LOGIN_INFO", "SAPISID", "__Secure-1PAPISID", "__Secure-3PAPISID"]),
        (Domains("x.com", "twitter.com"), ["x.com"], ["auth_token"]),
        (Domains("office.com", "microsoft.com", "cloud.microsoft", "microsoft365.com", "sharepoint.com", "outlook.com", "live.com",
            "azure.com", "bing.com", "xbox.com"), ["login.microsoftonline.com", "login.live.com"], []),
        (Domains("atlassian.net", "bitbucket.org", "trello.com"), ["id.atlassian.com"], []),
        (Domains("icloud.com"), ["idmsa.apple.com"], [])
    ];

    /// How the names start of the cookies that bot checks and load balancers,
    /// such as Cloudflare's, Akamai's, Imperva's, Amazon's and F5's, give every
    /// visitor of the sites behind them.
    private static readonly string[] VisitorCookies = ["__cf", "_cfuvid", "cf_", "ak_bmsc", "bm_", "_abck", "akaalb_", "incap_ses_",
        "visid_incap_", "nlbi_", "reese84", "AWSALB", "AWSELB", "aws-waf-token", "datadome", "_px", "BIGipServer", "ARRAffinity"];

    /// What a site remembers a visitor by for a while goes within a day. What
    /// keeps someone signed in lasts longer.
    private static readonly TimeSpan Lasting = TimeSpan.FromDays(1);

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
        SignInHosts = [.. sharing.SelectMany(shared => shared.Hosts.Where(signIn =>
            !shared.Sites.Any(site => site.Holds(host) && site.Holds(signIn))))];
        session = [.. sharing.SelectMany(shared => shared.Session)];
    }

    /// The site `url` belongs to, or null for an address no website has.
    public static SignInSite? Of(string? url) =>
        url is not null && new WebAddress(url).Origin is { } origin ? new(url, origin.Host.ToLowerInvariant()) : null;

    #endregion

    #region Actions - Matching

    /// Whether `url` is a page of the site's host, with or without its `www.`.
    /// Two other hosts of one domain may be two people's sites, as
    /// `a.github.io` and `b.github.io` are.
    public bool Holds(string? url) => Of(url) is { } other && Bare(other.Host) == Bare(Host);

    private static string Bare(string host) => host.StartsWith("www.", StringComparison.Ordinal) ? host["www.".Length..] : host;

    #endregion

    #region Actions - Cookies

    /// Whether `cookie` is one of a sign-in host's rather than the site's own.
    public bool SignsInElsewhere(SiteCookie cookie) => SignInHosts.Any(cookie.Reaches);

    /// Whether a request to the site's host or to a sign-in host carries
    /// `cookie`. One kept partitioned under the site is a third party's.
    public bool Carries(SiteCookie cookie) => cookie.Reaches(Host) || SignsInElsewhere(cookie);

    /// Whether `cookie` is part of a session at the site, which goes along
    /// whole. What another host, a third party or a bot check keeps is not.
    public bool IsOfSession(SiteCookie cookie) => Carries(cookie) && !IsVisitors(cookie);

    /// The cookies of one engine that show someone signed in with them, beside
    /// `others`, the other engine's. Where the site's session cookies are
    /// known, they alone do. Anywhere else a cookie only the server reads does,
    /// unless the other engine has it too, as a visitor's would be, or it is
    /// one every visitor gets. An empty one is a session that ended.
    public IReadOnlyList<SiteCookie> SignIns(IReadOnlyList<SiteCookie> cookies, IReadOnlyList<SiteCookie> others) {
        if (session.Count > 0)
            return [.. cookies.Where(cookie => session.Contains(cookie.Name) && cookie.Value.Length > 0 && Carries(cookie))];
        var shared = others.Where(IsSecret).Select(Slot).ToHashSet();
        return [.. cookies.Where(cookie => IsSecret(cookie) && !shared.Contains(Slot(cookie)))];
    }

    /// Whether `signIns` outlast `others`, what the other engine has to show
    /// for a sign-in: only they hold a cookie that stays longer than a visit.
    /// Known session cookies need no such guess.
    public bool Outlasts(IReadOnlyList<SiteCookie> signIns, IReadOnlyList<SiteCookie> others, DateTimeOffset now) =>
        session.Count == 0 && signIns.Any(cookie => cookie.Expires - now > Lasting) && !others.Any(cookie => cookie.Expires - now > Lasting);

    /// Whether both engines hold a cookie of one name that only the server
    /// reads, and not with one value: each may be a session of its own, and
    /// nothing tells which is newer.
    public bool Conflict(IReadOnlyList<SiteCookie> cookies, IReadOnlyList<SiteCookie> others) =>
        cookies.Where(cookie => IsSecret(cookie) && Carries(cookie)).Any(cookie =>
            others.Any(other => IsSecret(other) && Slot(other) == Slot(cookie) && other.Value != cookie.Value));

    private static bool IsSecret(SiteCookie cookie) =>
        cookie is { HttpOnly: true, Partition: null, Value.Length: > 0 } && !IsVisitors(cookie);

    private static bool IsVisitors(SiteCookie cookie) =>
        VisitorCookies.Any(start => cookie.Name.StartsWith(start, StringComparison.Ordinal));

    /// What the server reads `cookie` as: its name, for any that a request to
    /// the page carries, whichever domain or path it was set for.
    private (string Name, string Host) Slot(SiteCookie cookie) =>
        (cookie.Name, Carries(cookie) ? Host : cookie.Domain.ToLowerInvariant());

    private static SiteDomain[] Domains(params string[] names) => [.. names.Select(name => new SiteDomain(name))];

    #endregion
}

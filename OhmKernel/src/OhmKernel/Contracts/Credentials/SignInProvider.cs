using OhmKernel.Domain;

namespace OhmKernel.Contracts;

/// A company whose account signs people in to other sites, as Sign in with
/// Apple does. `All` lists the ones people know by name; any other, such as a
/// university's or an employer's, goes by the host that signs people in.
public sealed class SignInProvider {
    #region Static Variables

    public static readonly SignInProvider Google = new(name: "google", title: "Google", "accounts.google.com");
    public static readonly SignInProvider Apple = new(name: "apple", title: "Apple", "appleid.apple.com/auth");
    public static readonly SignInProvider Microsoft = new(name: "microsoft", title: "Microsoft", "login.microsoftonline.com",
        "login.live.com", "login.microsoft.com");
    public static readonly SignInProvider GitHub = new(name: "github", title: "GitHub", "github.com/login/oauth");
    public static readonly SignInProvider GitLab = new(name: "gitlab", title: "GitLab", "gitlab.com/oauth/authorize");
    public static readonly SignInProvider Facebook = new(name: "facebook", title: "Facebook", "facebook.com/dialog/oauth");
    public static readonly SignInProvider X = new(name: "x", title: "X", "x.com/i/oauth2", "twitter.com/i/oauth2", "api.x.com/oauth",
        "api.twitter.com/oauth");
    public static readonly SignInProvider LinkedIn = new(name: "linkedin", title: "LinkedIn", "linkedin.com/oauth");
    public static readonly SignInProvider Amazon = new(name: "amazon", title: "Amazon", "amazon.com/ap/oa");
    public static readonly SignInProvider Slack = new(name: "slack", title: "Slack", "slack.com/openid", "slack.com/oauth");
    public static readonly SignInProvider Discord = new(name: "discord", title: "Discord", "discord.com/oauth2");
    public static readonly SignInProvider Naver = new(name: "naver", title: "Naver", "nid.naver.com/oauth2");
    public static readonly SignInProvider Kakao = new(name: "kakao", title: "Kakao", "kauth.kakao.com/oauth", "accounts.kakao.com/login");
    public static readonly SignInProvider Line = new(name: "line", title: "LINE", "access.line.me/oauth2");

    public static IReadOnlyList<SignInProvider> All { get; } = [Google, Apple, Microsoft, GitHub, GitLab, Facebook, X, LinkedIn, Amazon,
        Slack, Discord, Naver, Kakao, Line];

    #endregion

    #region Variables

    public string Name { get; }

    /// The company as people name it, which no language translates.
    public string Title { get; }

    /// Where it signs people in for other sites: a host, and the start of the
    /// path where the host does more than that.
    public IReadOnlyList<string> Addresses { get; }

    #endregion

    #region Constructors

    private SignInProvider(string name, string title, params string[] addresses) {
        Name = name;
        Title = title;
        Addresses = addresses;
    }

    #endregion

    #region Actions - Lookup

    public static SignInProvider? Named(string? name) => All.FirstOrDefault(provider => provider.Name == name);

    /// The provider that signs people in at `address`, or null for none.
    internal static SignInProvider? At(Uri address) => All.FirstOrDefault(provider => provider.Addresses.Any(place => {
        var (host, path) = place.IndexOf('/', StringComparison.Ordinal) is var slash and >= 0 ? (place[..slash], place[slash..]) : (place, "");
        // Facebook puts its version before the path.
        return new SiteDomain(host).Holds(address.IdnHost.ToLowerInvariant())
            && address.AbsolutePath.Contains(path, StringComparison.OrdinalIgnoreCase);
    }));

    /// Whether `host` is one of the provider's own.
    internal bool Holds(string host) => Addresses.Any(place => new SiteDomain(place.Split('/', 2)[0]).Holds(host));

    #endregion
}

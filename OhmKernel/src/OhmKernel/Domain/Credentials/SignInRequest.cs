using OhmKernel.Contracts;

namespace OhmKernel.Domain;

/// A site's request to a provider to sign the person in, read from the address
/// it sent them to. Only the provider and an account the address names are
/// kept of it.
internal sealed record SignInRequest(string Provider, bool IsKnown, string Account, CredentialOrigin Origin) {
    #region Static Variables

    private const int MaximumAccountLength = 254;
    private static readonly string[] Hints = ["login_hint", "LoginHint", "username", "login"];
    private static readonly string[] Answers = ["code", "id_token", "access_token", "SAMLResponse", "ticket"];

    #endregion

    #region Actions - Reading

    /// The request `url` makes for a page of `site`, or null for any other
    /// address. A site's own sign-in on another of its hosts is no provider's,
    /// unless it speaks what only an organization's sign-in speaks: SAML,
    /// Shibboleth, WS-Federation or CAS.
    public static SignInRequest? Read(string url, string site) {
        if (!Uri.TryCreate(url, UriKind.Absolute, out var address) || WebScheme.Named(address.Scheme) is null) return null;
        string host = address.IdnHost.ToLowerInvariant();
        string path = address.AbsolutePath;
        if (host == site || path.Contains("logout", StringComparison.OrdinalIgnoreCase)
            || path.Contains("signout", StringComparison.OrdinalIgnoreCase)) return null;
        var query = Query(address);
        var origin = new CredentialOrigin(address.Scheme, host, address.Port);
        bool isOwn = SiteDomain.Registrable(host) == SiteDomain.Registrable(site);
        if (SignInProvider.At(address) is { } known) return isOwn ? null : new(known.Name, true, NamedAccount(query), origin);
        bool isOrganization = query.ContainsKey("SAMLRequest") || query.GetValueOrDefault("wa") == "wsignin1.0"
            || path.StartsWith("/idp/", StringComparison.OrdinalIgnoreCase)
            || path.EndsWith("/cas/login", StringComparison.OrdinalIgnoreCase) && query.ContainsKey("service");
        bool asksForAccount = query.ContainsKey("client_id") && (query.ContainsKey("redirect_uri") || query.ContainsKey("response_type"));
        return isOrganization || asksForAccount && !isOwn ? new(host, false, NamedAccount(query), origin) : null;
    }

    /// Whether a provider answered `url` with a refusal, as it does when the
    /// person cancels.
    public static bool IsRefused(string url) => Uri.TryCreate(url, UriKind.Absolute, out var address)
        && Query(address) is var query && (query.ContainsKey("error") || query.ContainsKey("denied")) && !Answers.Any(query.ContainsKey);

    /// `text` as an account's name: an email address, or a name of one line,
    /// and empty for anything else, such as the number a provider keeps for it.
    public static string AccountNamed(string? text) {
        string account = (text ?? "").Trim();
        return account.Length <= MaximumAccountLength && !account.Any(char.IsControl) && account.Any(char.IsLetter) ? account : "";
    }

    private static string NamedAccount(Dictionary<string, string> query) =>
        Hints.Select(hint => AccountNamed(query.GetValueOrDefault(hint))).FirstOrDefault(account => account.Contains('@', StringComparison.Ordinal)) ?? "";

    private static Dictionary<string, string> Query(Uri address) {
        var query = new Dictionary<string, string>(StringComparer.Ordinal);
        foreach (string part in (address.Query.TrimStart('?') + "&" + address.Fragment.TrimStart('#')).Split('&', StringSplitOptions.RemoveEmptyEntries)) {
            var parameter = new QueryParameter(part);
            query.TryAdd(parameter.Name, parameter.Value);
        }
        return query;
    }

    #endregion
}

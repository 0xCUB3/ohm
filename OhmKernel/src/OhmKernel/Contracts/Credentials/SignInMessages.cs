namespace OhmKernel.Contracts;

#region Changes

/// The page `PageId` names, or a window it opened, came back from `SignIn`'s
/// provider signed in to its site. The Space `SpaceId` remembers it with its
/// other logins, under the same rules as a password it offers to save.
public sealed record SignedInWithProvider(Guid PageId, Guid SpaceId, ProviderSignIn SignIn) : Change;

#endregion

#region Models

/// How a person signs in to a site with an account they have elsewhere.
/// `Site` is where they set out from and `OtherSites` the hosts of its own
/// they passed through. `Provider` is a `SignInProvider`'s name, or the host
/// that signed them in, and `Account` the address or name it showed, empty
/// when it showed none. `Page` is the path of the page that led there and
/// `Control` what they pressed on it, null when the site sent them by itself.
public sealed record ProviderSignIn(CredentialOrigin Site, IReadOnlyList<CredentialOrigin> OtherSites, string Provider, string Account,
    string? Page, string? Control);

/// What a page shows about being signed in: whether it `Asks` the person to,
/// with a form or a way to one, whether it offers a way out, which only
/// someone signed in needs, and the one account it names, if it names one.
public sealed record SignInSight(bool Asks, bool OffersWayOut, string? Account);

/// Where a page stands in signing in with an account the person has elsewhere.
public enum SignInStage {
    None,

    /// The person pressed something on a page that asks them to sign in.
    Asked,

    /// The page, or a window it opened, is with the provider.
    Away,

    /// It came back, and has yet to show that it is signed in.
    Back
}

#endregion

using OhmKernel.Contracts;
using OhmKernel.Domain;

namespace OhmKernel.Application;

/// Learns how a person signs in to a site with an account they have elsewhere,
/// from what really happened: the site asked them to sign in, or sent them by
/// itself, to a provider's page, and they came back to it signed in. A window
/// the site opened for it shares the site's watch. A sign-in that was refused,
/// closed, left or never proven teaches nothing.
///
/// None, Asked, Away, Back, None: `Press` asks, `Head` goes away and comes
/// back, `Close` comes back or gives up, and `See` proves it.
internal sealed class SignInWatch(Guid pageId) {
    #region Types

    /// One sign-in on its way. `Provider` is null until the page is there.
    /// `Through` is another site it headed through, which may have only sent it
    /// on or may be the one it signs in to: where it comes back to tells.
    /// `IsAsked` says the site was seen asking, so a page of it that no longer
    /// does is proof enough.
    private sealed record Way(CredentialOrigin Site, IReadOnlyList<CredentialOrigin> OtherSites, CredentialOrigin? Through,
        SignInRequest? Provider, string Account, string? Page, string? Control, bool IsAsked, DateTimeOffset Since);

    #endregion

    #region Static Variables

    /// How long a site that asked waits for the person to go to a provider,
    /// how long they may take there, a second factor included, and how long
    /// the site then has to show it worked.
    private static readonly TimeSpan AskedLifetime = TimeSpan.FromMinutes(10);
    private static readonly TimeSpan AwayLifetime = TimeSpan.FromMinutes(20);
    private static readonly TimeSpan BackLifetime = TimeSpan.FromSeconds(60);

    /// How soon after a page loads its going to a provider is the site's own
    /// doing, when the person pressed nothing.
    private static readonly TimeSpan OwnDoing = TimeSpan.FromSeconds(10);

    /// How long a page must go on looking signed in, so one still drawing
    /// itself, or on its way elsewhere, proves nothing.
    private static readonly TimeSpan Settling = TimeSpan.FromSeconds(1);

    #endregion

    #region Variables

    private Way? way;
    private DateTimeOffset? provenSince;

    /// The site the page itself last headed to, since when, and when the person
    /// last pressed anything on it.
    private (SiteOrigin Origin, DateTimeOffset At, DateTimeOffset? PressedAt)? landing;

    public SignInStage Stage { get; private set; }

    #endregion

    #region Actions - Watching

    /// An unrelated link can follow its own website rule while the site waits.
    public SignInWatch? ForLink(string? url, Engine? chosen) =>
        Stage != SignInStage.None && (chosen is null || ContinuesAt(url)) ? this : null;

    /// Whether a new tab continues this sign-in at the site or its provider.
    private bool ContinuesAt(string? url) => way is { } active && url is not null && new WebAddress(url).Origin is { } origin
        && (IsSites(origin.Host) || active.Provider is { } provider && IsProviders(provider, origin.Host)
            || SignInRequest.Read(url, active.Site.Host) is not null);

    /// The person pressed `control` on `page`, in its document or in a frame
    /// of `frame`'s, while it showed `sight`. A provider's own button in a
    /// frame needs no page of its own to sign the person in, as One Tap does.
    public void Press(Page page, CredentialOrigin frame, SignInSight sight, string? control, DateTimeOffset now) {
        Expire(now);
        if (page.Id == pageId && landing is { } landed) landing = landed with { PressedAt = now };
        if (page.DocumentAddress is not { } url || new WebAddress(url).Origin is not { IsSecureContext: true } origin) return;
        if (Stage == SignInStage.Away && !IsSites(origin.Host)) {
            Name(sight.Account);
            return;
        }
        var site = Credential(origin);
        var framed = frame.Host == origin.Host ? null : SignInRequest.Read(frame.Spelling + "/", origin.Host);
        if (framed is null && (!sight.Asks || sight.OffersWayOut)) {
            Leave();
            return;
        }
        // A site's own sign-in page on another host leads back to where the person set out.
        bool continues = way is { Provider: null } asked && asked.Site != site && IsSame(asked.Site.Host, site.Host);
        Enter(framed is null ? SignInStage.Asked : SignInStage.Back, new Way(continues ? way!.Site : site,
            continues ? [.. way!.OtherSites, site] : [], Through: null, framed,
            framed is null ? "" : SignInRequest.AccountNamed(sight.Account), new Uri(url).AbsolutePath, control, IsAsked: sight.Asks, now), now);
    }

    /// `page` is heading to `url`, or `commits` there. `replays` says it goes
    /// back or forward to it.
    public void Head(Page page, string url, bool commits, bool replays, DateTimeOffset now) {
        Expire(now);
        if (new WebAddress(url).Origin is not { } origin) return;
        bool isOwn = page.Id == pageId;
        if (SignInRequest.Read(url, way?.Site.Host ?? landing?.Origin.Host ?? origin.Host) is { } request) {
            if (way is null && isOwn && landing is { Origin.IsSecureContext: true } left && now - left.At < OwnDoing
                && !(now - left.PressedAt < OwnDoing))
                Enter(SignInStage.Away, new Way(Credential(left.Origin), [], Through: null, request, request.Account, Page: null,
                    Control: null, IsAsked: true, now), now);
            else if (way is { } going) Enter(SignInStage.Away, Reaching(request, going), now);
            return;
        }
        if (Stage == SignInStage.Asked && isOwn && !IsSites(origin.Host)) {
            if (commits) Leave();
            else way = way! with { Through = Credential(origin) };
        }
        if (Stage == SignInStage.Away && IsSites(origin.Host)) {
            if (SignInRequest.IsRefused(url) || replays) Leave();
            else if (commits) Enter(SignInStage.Back, way!, now);
        }
        if (isOwn) {
            bool stays = landing is { } known && IsSame(known.Origin.Host, origin.Host);
            landing = (origin, stays && !commits ? landing!.Value.At : now, stays ? landing!.Value.PressedAt : null);
        }
    }

    /// `going` once it reached `request`. A company people know by name is what
    /// they signed in with, whichever sign-in page of the site's sent them on
    /// to it and whatever it asks for next.
    private static Way Reaching(SignInRequest request, Way going) => going.Provider switch {
        null => going with { Provider = request, Account = request.Account },
        { IsKnown: false } passed when request.IsKnown =>
            going with { Provider = request, Account = request.Account, OtherSites = [.. going.OtherSites, passed.Origin] },
        _ => going
    };

    /// `page`, a window the site opened, closed: `byItself`, as a provider's
    /// does once it is done, or because the person closed it.
    public void Close(Page page, bool byItself, DateTimeOffset now) {
        if (page.Id == pageId || Stage != SignInStage.Away) return;
        if (byItself) Enter(SignInStage.Back, way!, now);
        else Leave();
    }

    /// `page` shows `sight`. The provider's page names the account; the site's,
    /// once back, proves the sign-in when it no longer asks for one. Answers
    /// what it proved.
    public ProviderSignIn? See(Page page, SignInSight sight, DateTimeOffset now) {
        Expire(now);
        if (page.DocumentAddress is not { } url || new WebAddress(url).Origin is not { } origin) return null;
        if (Stage == SignInStage.Away && !IsSites(origin.Host)) Name(sight.Account);
        // A window that is about to close says nothing about the site that opened it.
        if (Stage != SignInStage.Back || page.Id != pageId && page.TabId is null || !IsSites(origin.Host)) return null;
        if (sight.Asks || !way!.IsAsked && !sight.OffersWayOut) {
            provenSince = null;
            return null;
        }
        provenSince ??= now;
        if (now - provenSince < Settling) return null;
        var here = Credential(origin);
        var proven = IsSame(way.Site.Host, here.Host) || way.OtherSites.Any(site => IsSame(site.Host, here.Host))
            ? new ProviderSignIn(way.Site, [.. way.OtherSites.Distinct()], way.Provider!.Provider, way.Account, way.Page, way.Control)
            : new ProviderSignIn(here, [], way.Provider!.Provider, way.Account, Page: null, Control: null);
        Leave();
        return proven;
    }

    #endregion

    #region Mutators

    private void Enter(SignInStage stage, Way next, DateTimeOffset now) => (Stage, way, provenSince) = (stage, next with { Since = now }, null);

    private void Leave() => (Stage, way, provenSince) = (SignInStage.None, null, null);

    private void Expire(DateTimeOffset now) {
        var lifetime = Stage switch { SignInStage.Asked => AskedLifetime, SignInStage.Away => AwayLifetime, _ => BackLifetime };
        if (way is { } waiting && now - waiting.Since > lifetime) Leave();
    }

    private void Name(string? account) {
        if (SignInRequest.AccountNamed(account) is { Length: > 0 } named) way = way! with { Account = named };
    }

    /// Whether `host` is one of the site the person set out from, or of its
    /// own sign-in, rather than the provider's.
    private bool IsSites(string host) => way is { } known
        && (known.Provider is null || !IsProviders(known.Provider, host))
        && known.OtherSites.Append(known.Site).Append(known.Through ?? known.Site).Any(site => IsSame(site.Host, host));

    private static bool IsSame(string host, string other) => SiteDomain.Registrable(host) == SiteDomain.Registrable(other);

    private static bool IsProviders(SignInRequest provider, string host) => SignInProvider.Named(provider.Provider)?.Holds(host) ?? provider.Provider == host;

    private static CredentialOrigin Credential(SiteOrigin origin) => new(origin.Scheme, origin.Host, origin.Port);

    #endregion
}

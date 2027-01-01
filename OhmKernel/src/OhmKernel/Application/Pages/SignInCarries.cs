using OhmKernel.Contracts;
using OhmKernel.Domain;

namespace OhmKernel.Application;

/// Takes a site's sign-in along as a page moves between engines, which keep
/// their cookies apart, or opens on the one its site is chosen for. Before the
/// engine a page enters creates it, that engine takes the cookies the one it
/// leaves keeps for the site the page heads to, and for the hosts that keep
/// its sign-in (`SignInSite`), in the page's own profile. Nothing is carried
/// for a private page, for a profile a locked Space holds or a Space being
/// deleted, or for any other site, and nothing is ever removed. The cookies
/// pass through memory only: no change, query or record holds one, so no page,
/// extension or agent sees them. Whatever happens to a carry, its page opens.
internal sealed class SignInCarries(Device device, DataDeletions deletions, IIdSource ids, IClock clock) {
    #region Types

    /// One page's carry, until its new engine creates the page.
    private sealed class Carry(Page page, Engine left, Engine entered, SignInSite site, bool leavesSite) {
        public Page Page { get; } = page;
        public Engine Left { get; } = left;
        public Engine Entered { get; } = entered;
        public SignInSite Site { get; } = site;
        /// Whether the page showed the site on the engine it leaves.
        public bool LeavesSite { get; } = leavesSite;
        public IReadOnlyList<SiteCookie>? Kept { get; set; }
        public IReadOnlyList<SiteCookie>? Held { get; set; }
    }

    #endregion

    #region Variables

    /// Each answer a carry waits for, by its reading or writing.
    private readonly Dictionary<Guid, Carry> waiting = [];

    #endregion

    #region Actions - Carrying

    /// Starts taking the sign-in for `url` from `left`, where `page` is live or
    /// would have opened, to `entered`, unless none may go. The page, or the
    /// one whose link opened it, showed `document` there. True when the page
    /// must wait for it before its new engine creates it.
    public bool Begin(Page page, Engine left, Engine entered, string? url, string? document, Action<Engine, EngineCommand> issue) {
        // A retired engine drops the reading, and the page would wait for its answer forever.
        if (left.IsRetired || SignInSite.Of(url) is not { } site || !MayCarry(page)) return false;
        var carry = new Carry(page, left, entered, site, leavesSite: site.Holds(document));
        foreach (var engine in new[] { left, entered }) {
            var reading = ids.Next();
            waiting[reading] = carry;
            issue(engine, new ReadSiteCookies(page.ProfileId, site.Host, site.SignInHosts, reading));
        }
        return true;
    }

    /// One engine read its cookies; once both have, the engine the page enters
    /// takes what it should, when the page still waits and its Space still lets it.
    public void Read(Guid reading, Engine engine, IReadOnlyList<SiteCookie> cookies, Pages pages, Action<Engine, EngineCommand> issue) {
        if (!waiting.TryGetValue(reading, out var carry)) return;
        bool isLeft = ReferenceEquals(engine, carry.Left) && carry.Kept is null;
        if (!isLeft && !ReferenceEquals(engine, carry.Entered)) return;
        waiting.Remove(reading);
        if (isLeft) carry.Kept = cookies;
        else carry.Held = cookies;
        if (carry.Kept is not { } kept || carry.Held is not { } held) return;
        var taken = Waits(carry, pages) && MayCarry(carry.Page) ? Taken(kept, held, carry.Site, carry.LeavesSite, clock.Now) : [];
        if (taken.Count == 0) {
            Finish(carry, pages, issue);
            return;
        }
        var writing = ids.Next();
        waiting[writing] = carry;
        issue(carry.Entered, new WriteSiteCookies(carry.Page.ProfileId, carry.Site.Url, taken, writing));
    }

    /// The engine the page enters keeps the cookies, so it can create the page.
    public void Written(Guid writing, Engine engine, Pages pages, Action<Engine, EngineCommand> issue) {
        if (!waiting.TryGetValue(writing, out var carry) || !ReferenceEquals(engine, carry.Entered)) return;
        waiting.Remove(writing);
        Finish(carry, pages, issue);
    }

    /// Ends every carry: website data is being cleared, which one could bring
    /// back, or an engine that would answer is gone. Its page opens without.
    public void Abandon(Pages pages, Action<Engine, EngineCommand> issue) {
        var carries = waiting.Values.Distinct().ToArray();
        waiting.Clear();
        foreach (var carry in carries) Finish(carry, pages, issue);
    }

    private static void Finish(Carry carry, Pages pages, Action<Engine, EngineCommand> issue) {
        if (Waits(carry, pages)) pages.Create(carry.Page, issue);
    }

    /// Whether the page still waits to open on the engine the carry is for: it
    /// may have closed or moved on meanwhile.
    private static bool Waits(Carry carry, Pages pages) =>
        ReferenceEquals(pages.Hosted(carry.Page.Id), carry.Page) && ReferenceEquals(carry.Page.Engine, carry.Entered)
            && carry.Page.AwaitsCreation;

    #endregion

    #region Actions - Rules

    /// Whether the page's profile may have cookies read or written for it now.
    /// None are while website data is being cleared, which they could bring back.
    private bool MayCarry(Page page) =>
        !deletions.AnyUnderWay && device.Attached(page.WorkspaceId) is { IsPrivateBrowsing: false } workspace && !workspace.IsDeleting(page.SpaceId)
            && device.LockedSpace(page.ProfileId) is null;

    /// The cookies the engine a page enters takes: `kept`, what the one it
    /// leaves keeps, or none, for the site and for its sign-in hosts apart, so
    /// each stays one engine's session rather than a mix of two. Those that
    /// expired, and those the engine holds already, stay behind, and so do
    /// those that are no part of the session where the engine has its own.
    internal static IReadOnlyList<SiteCookie> Taken(IReadOnlyList<SiteCookie> kept, IReadOnlyList<SiteCookie> held, SignInSite site,
        bool leavesSite, DateTimeOffset now) =>
        [.. new[] { false, true }.SelectMany(elsewhere => {
            SiteCookie[] left = [.. kept.Where(cookie => site.SignsInElsewhere(cookie) == elsewhere && !(cookie.Expires <= now))];
            SiteCookie[] entered = [.. held.Where(cookie => site.SignsInElsewhere(cookie) == elsewhere && !(cookie.Expires <= now))];
            if (!Replaces(left, entered, site, leavesSite && !elsewhere, now)) return [];
            return left.Where(cookie => site.IsOfSession(cookie) || entered.All(own => own.Identity != cookie.Identity))
                .Select(cookie => cookie.Over(entered)).Except(entered);
        })];

    /// Whether the cookies of the engine a page leaves replace those of the one
    /// it enters. The only engine signed in wins (`SignInSite.SignIns`).
    /// Otherwise the engine the person was using the site in has the newer
    /// session: the one the page leaves when it showed the site there, and the
    /// one it enters, if it knows the site at all, when not. That one gives way
    /// too when all it has to show for a sign-in is what a visit leaves, unless
    /// the two hold different sessions of one name. What it keeps for other
    /// hosts of the site signs nobody in to this one.
    private static bool Replaces(SiteCookie[] left, SiteCookie[] entered, SignInSite site, bool leavesSite, DateTimeOffset now) {
        var leftSignIns = site.SignIns(left, entered);
        SiteCookie[] enteredSignIns = [.. site.SignIns(entered, left).Where(site.Carries)];
        if (leavesSite) return leftSignIns.Count > 0 || enteredSignIns.Length == 0;
        return entered.Length == 0
            || leftSignIns.Count > 0 && (enteredSignIns.Length == 0
                || !site.Conflict(entered, left) && site.Outlasts(leftSignIns, enteredSignIns, now));
    }

    #endregion
}

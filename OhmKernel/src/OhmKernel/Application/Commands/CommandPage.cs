using OhmKernel.Contracts;
using OhmKernel.Domain;

namespace OhmKernel.Application;

/// A hosted page as a command turn sees it, pairing the `Page` with the host's
/// `CommandPageFacts` and owning the site-level rules that act on that page.
internal sealed class CommandPage {
    #region Variables

    private readonly Page page;
    private readonly CommandPageFacts? facts;

    /// The underlying hosted page.
    internal Page Page => page;

    internal Guid Id => page.Id;
    internal Guid ProfileId => page.ProfileId;
    internal Guid? TabId => page.TabId;
    internal Engine Engine => page.Engine;
    internal PageLiveState Live => page.Live;
    internal PageHistory History => page.History;
    internal Guid? OpenerTabId => page.OpenerTabId;

    /// The page's committed document address, falling back to its live URL.
    internal string? DocumentAddress => page.DocumentAddress ?? page.Live.Url;

    /// The page's live URL, falling back to its committed document address.
    internal string? SiteAddress => page.Live.Url ?? page.DocumentAddress;

    /// Whether the page has a committed or displayed document, honoring
    /// `CommandPageFacts.HasDocument` when supplied.
    internal bool HasDocument => facts?.HasDocument ?? DocumentAddress is not null;

    /// The normalized DNS host of `SiteAddress`, or null when the page shows no
    /// valid site host.
    internal string? SiteHost {
        get {
            if (SiteAddress is not { } address) return null;
            if (!Uri.TryCreate(address, UriKind.Absolute, out var uri)) return null;
            string host = uri.DnsSafeHost.Trim().ToLowerInvariant();
            return host.Length is > 0 and <= SiteOrigin.MaximumDnsHostLength ? host : null;
        }
    }

    /// Whether the page currently displays a site with a non-empty DNS host.
    internal bool ShowsSite => SiteHost is not null;

    /// The HTTP(S) web origin of `DocumentAddress`, or null when it is not a
    /// valid web origin.
    internal SiteOrigin? WebOrigin => DocumentAddress is { } address ? WebOriginOf(address) : null;

    #endregion

    #region Constructors

    internal CommandPage(Page page, CommandPageFacts? facts) {
        this.page = page;
        this.facts = facts;
    }

    #endregion

    #region Actions - Capabilities and Links

    /// Whether this page's own engine supports `capability`.
    internal bool Supports(EngineCapability capability) => page.Engine.Supports(capability);

    /// Produces a Super Copy `CopiedLink` for this page, or null when it has no
    /// document address.
    internal CopiedLink? CopiedLink(CommandExecution run) =>
        HasDocument && DocumentAddress is { } address ? run.MakeCopiedLink(address, page.Live.Title) : null;

    /// The zoom factor this page currently shows: the host's live zoom when
    /// finite, else the profile's saved zoom for its site, else `defaultZoom`.
    internal double CurrentZoom(CommandExecution run, double defaultZoom) {
        if (facts?.CurrentZoom is { } live && double.IsFinite(live)) return live;
        if (DocumentAddress is { } address && run.App.Pages.Shown(page) is { } space
            && run.App.Device.SiteZoom(page, space, address).Factor is { } saved) {
            return saved;
        }
        return defaultZoom;
    }

    #endregion

    #region Actions - Site Controls

    /// Turns content blocking off or back on for this page's web origin in its
    /// Space and requests a reload.
    internal void ToggleContentBlocking(CommandExecution run) {
        if (!HasDocument || !Supports(EngineCapability.ContentBlocking)) return;
        if (WebOrigin is not { } origin) return;
        if (!run.App.Device.Blocks(page.SpaceId, origin: null)) return;
        if (run.App.Pages.Shown(page) is null) return;
        bool blocks = run.App.Device.Blocks(page.SpaceId, origin);
        run.App.Device.SetBlocking(page.SpaceId, origin, !blocks, run.Changes);
        run.Request(new ReloadHostPage(page.Id));
    }

    /// Removes the person's element-hiding filters for this page's site and
    /// requests a reload when any rule was removed.
    internal void ShowBlockedElements(CommandExecution run) {
        if (!Supports(EngineCapability.ContentBlocking)) return;
        if (SiteAddress is not { } address || WebOriginOf(address) is null) return;
        if (!new UnblockElements(address).RemoveFilters(run.App)) return;
        run.Changes.Publish(new FilterListsChanged(run.App.Filters.States()));
        run.Request(new ReloadHostPage(page.Id));
    }

    /// Erases `category` for this page's site in its profile and requests an
    /// origin reload.
    internal void ClearSiteData(BrowsingDataCategory category, CommandExecution run) {
        if (!category.ClearsBySite || SiteHost is not { } host) return;
        if (run.App.Device.LockedSpace(page.ProfileId) is not null) return;
        var intent = new DeleteSiteData(run.NextId(), page.ProfileId, run.IsPrivate, [host], [category]);
        run.CommitDataDeletion(intent);
        run.Request(new ReloadHostPageFromOrigin(page.Id));
    }

    private static SiteOrigin? WebOriginOf(string address) =>
        new WebAddress(address).Origin is { IsValid: true } origin && WebScheme.Named(origin.Scheme) is not null
            ? origin
            : null;

    #endregion
}

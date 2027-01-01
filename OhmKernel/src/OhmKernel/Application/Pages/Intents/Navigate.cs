using OhmKernel.Application;
using OhmKernel.Domain;

namespace OhmKernel.Contracts;

/// Asks a page to load what the person typed or chose: an address, or words
/// the Space's search engine looks up. The core resolves `Input` by the
/// address rules of the page's Space and engine, shows the page heading there
/// and asks the page's engine to load it. Refused when the page is not open or
/// its engine holds no page to load into, its Space is locked or being
/// deleted, or `Input` names nothing a page can load, as blank input does.
public sealed record Navigate(Guid PageId, string Input) : PageIntent {
    #region Actions - Pages

    internal override void Apply(Pages pages, PageTurn turn) {
        AddressResolution? typed = null;
        Load(pages, turn, PageId, (provider, showsInternalPages) => (typed = AddressResolution.Typed(Input, provider, showsInternalPages)).Url);
        if (typed is not null) pages.Hosted(PageId)?.FallBackToHttp(typed);
    }

    /// Loads into page `pageId` the address `resolve` makes for what its Space
    /// searches with and whether its engine shows internal pages. A
    /// load to a site chosen for another registered engine moves the page
    /// there, which loads it instead. The palette can bind a fallback to this load.
    internal static void Load(Pages pages, PageTurn turn, Guid pageId, Func<SearchProvider, bool, string> resolve,
        AddressResolution? fallback = null, bool loadsStoredAddress = false) {
        var page = pages.Known(pageId);
        if (!page.Phase.HoldsEnginePage) throw new Rejected(new PageNotLoadable(page.Id));
        var space = pages.Hosting(pages.Device.Workspace(page.WorkspaceId), page.SpaceId);
        bool isPrivate = pages.Device.Workspace(page.WorkspaceId).Kind.IsPrivate;
        var url = resolve(pages.Device.SearchCatalog.For(space.Settings.BrowsingPreferences, isPrivate),
            page.Engine.Supports(EngineCapability.InternalPages));
        // A typed address or palette choice supersedes even a link still loading.
        if (!loadsStoredAddress) page.EndOpeningLink();
        fallback ??= pages.TakePaletteLoad(page, url);
        if (pages.Destined(page, space, url) is { } chosen) {
            turn.Closing.Move(page, chosen, url, RehostReason.SiteChoice, turn, fallback: fallback);
            return;
        }
        pages.Update(page, turn.Changes, () => page.Load(url));
        if (fallback is not null) page.FallBackToHttp(fallback);
        if (page.AwaitsCreation) page.LoadOnceCreated(url);
        else turn.Issue(page.Engine, new LoadPage(page.Id, url));
    }

    #endregion
}

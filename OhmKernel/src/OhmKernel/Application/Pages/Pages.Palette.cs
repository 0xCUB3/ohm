using OhmKernel.Contracts;
using OhmKernel.Domain;

namespace OhmKernel.Application;

internal sealed partial class Pages {
    #region Variables

    /// Fallbacks bound to the exact tab, window and address its palette pick opens.
    private readonly Dictionary<(Guid WorkspaceId, Guid TabId), (Guid SpaceId, Guid WindowId, AddressResolution Load)>
        paletteLoads = [];

    #endregion

    #region Actions - Navigation

    /// Waits for the platform to start the newly navigated tab's load.
    internal void ExpectPaletteLoad(Guid workspaceId, PaletteOrigin origin, Guid tabId, AddressResolution load) =>
        paletteLoads[(workspaceId, tabId)] = (origin.SpaceId, origin.WindowId, load);

    /// Takes the pending fallback only for the load of the tab the pick opened.
    internal AddressResolution? TakePaletteLoad(Page page, string url) =>
        page.TabId is { } tabId && paletteLoads.TryGetValue((page.WorkspaceId, tabId), out var expected)
            && page.SpaceId == expected.SpaceId && page.WindowId == expected.WindowId
            && paletteLoads.Remove((page.WorkspaceId, tabId)) && url == expected.Load.Url ? expected.Load : null;

    /// Drops fallbacks whose tab or owning window no longer has the picked address.
    private void PrunePaletteLoads() {
        foreach (var (key, expected) in paletteLoads.ToArray())
            if (device.OpenWindow(expected.WindowId) is null || Held(key.WorkspaceId, expected.SpaceId, key.TabId)?.Url != expected.Load.Url)
                paletteLoads.Remove(key);
    }

    #endregion
}

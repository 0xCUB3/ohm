using OhmKernel.Application;

namespace OhmKernel.Contracts;

#region Types

/// The popup to open, or whether to close the popup after the last eligible action.
public sealed record ExtensionPopupStep(string? ExtensionId, bool ClosesPopup);

#endregion

/// The next popup in toolbar pin order, followed by the page's remaining actions.
public sealed record NextExtensionPopup(IReadOnlyList<ExtensionAction> Pinned, IReadOnlyList<ExtensionAction> Page,
    string? Showing) : StandaloneQuery<ExtensionPopupStep> {
    #region Actions - Answering

    internal override ExtensionPopupStep Answer(StandaloneContext context) {
        var live = Page.ToLookup(action => action.Id, StringComparer.Ordinal);
        var order = Pinned.Select(action => live[action.Id].FirstOrDefault() ?? action)
            .Concat(Page)
            .Where(action => action.Enabled && action.HasPopup)
            .Select(action => action.Id)
            .Distinct(StringComparer.Ordinal)
            .ToList();
        if (order.Count == 0) return new(null, ClosesPopup: false);
        int next = Showing is null ? 0 : order.IndexOf(Showing) + 1;
        return next < order.Count ? new(order[next], ClosesPopup: false) : new(null, ClosesPopup: true);
    }

    #endregion
}

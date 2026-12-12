using OhmKernel.Application;
using OhmKernel.Domain;

namespace OhmKernel.Contracts;

/// Shows a tab in the origin Space.
/// `TabId`: The tab to show.
public sealed record PaletteTabTarget(Guid TabId) : PalettePickTarget {
    #region Actions - Selection

    /// Shows the target tab and recovers its page if necessary.
    internal override void Apply(CommitPalettePick pick, PaletteCommitContext context) => pick.ShowTab(TabId, context);

    /// A tab can learn its address or the folder whose first tab it is.
    internal override bool AllowsMemory(RememberPalettePick remember, PaletteCommitContext context) {
        var tab = context.Space.Tabs.FirstOrDefault(tab => tab.Id == TabId);
        if (tab is null) return false;
        var address = tab.SavedAddress ?? tab.Url;
        return remember.Destination == PaletteDestination.Address(address) && remember.Address == address
            || remember.Address is null && remember.Destination.Kind == PaletteDestinationKind.Folder
                && context.Space.Folders.Any(folder => folder.Id.ToString("D") == remember.Destination.Value && tab.FolderId == folder.Id);
    }

    #endregion
}

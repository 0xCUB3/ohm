namespace OhmKernel.Contracts;

/// The words the utility lists, their download rows and the Common Lists
/// controls show beside what their own fixed sets name. Each member's `Text`
/// is the Mac's String Catalog key for the same words, `%@` standing for text
/// and `%lld` for a count, so both platforms read one translation. A label
/// travels as its index in `All`, so `All` is append-only.
public sealed class UtilityLabel {
    #region Static Variables

    /// The empty state's title while a search matches nothing, as the Mac's
    /// `BrowserUtilityPresentation.noResultsTitle`.
    public static readonly UtilityLabel NoResults = new(name: "noResults", text: "No Results");

    /// The empty state's description while a filter leaves nothing, as the
    /// Mac's `BrowserUtilityPresentation.noFilteredItemsDescription`.
    public static readonly UtilityLabel NoFilteredItems = new(name: "noFilteredItems",
        text: "No items match the selected filter.");

    /// The search field's clear button.
    public static readonly UtilityLabel ClearSearch = new(name: "clearSearch", text: "Clear");

    /// An archived tab's row, naming the tab it restores, as `BrowserUtilityListRow` labels it.
    public static readonly UtilityLabel RestoreTab = new(name: "restoreTab", text: "Restore %@");

    /// A history row, naming the page it opens, as `BrowserUtilityListRow` labels it.
    public static readonly UtilityLabel OpenHistoryEntry = new(name: "openHistoryEntry", text: "Open %@");

    /// A history row's host and visit count, as the Mac's
    /// `BrowserUtilityPresentation.historyVisits(host:count:)`.
    public static readonly UtilityLabel HistoryVisits = new(name: "historyVisits", text: "%@ · %lld visits");

    /// The status of a transfer its engine paused, as `BrowserDownloadRowPresentation` says it.
    public static readonly UtilityLabel Paused = new(name: "paused", text: "Paused");

    /// A transfer's rate, a size each second.
    public static readonly UtilityLabel TransferRate = new(name: "transferRate", text: "%@/s");

    /// The time a transfer still needs.
    public static readonly UtilityLabel TimeRemaining = new(name: "timeRemaining", text: "%@ remaining");

    /// A transfer's rate and the time it still needs, on one line.
    public static readonly UtilityLabel TransferRateAndTimeRemaining = new(name: "transferRateAndTimeRemaining",
        text: "%@/s · %@ remaining");

    /// What a transfer of unknown size has received.
    public static readonly UtilityLabel BytesDownloaded = new(name: "bytesDownloaded", text: "%@ downloaded");

    /// What a transfer has received of its whole size.
    public static readonly UtilityLabel BytesOfTotal = new(name: "bytesOfTotal", text: "%@ of %@");

    /// A transfer's rate as the accessibility summary speaks it.
    public static readonly UtilityLabel TransferRateSpoken = new(name: "transferRateSpoken", text: "%@ per second");

    /// How many downloads a Space has, as the Mac's
    /// `BrowserUtilityPresentation.downloadCount(_:)`.
    public static readonly UtilityLabel DownloadsCount = new(name: "downloadsCount", text: "%lld downloads");

    /// How many downloads finished unseen.
    public static readonly UtilityLabel NewDownloadsCount = new(name: "newDownloadsCount", text: "%lld new downloads");

    /// The Common Lists button's help, as `BrowserSpaceSwitcherCommonListsButton` gives it.
    public static readonly UtilityLabel CommonListsTooltip = new(name: "commonListsTooltip",
        text: "Archive, History, and Downloads");

    /// The Common Lists button's state while its lists are open.
    public static readonly UtilityLabel Expanded = new(name: "expanded", text: "Expanded");

    /// The Common Lists button's state while its lists are closed.
    public static readonly UtilityLabel Collapsed = new(name: "collapsed", text: "Collapsed");

    /// The state of the fan's destination for the list on show, as the Mac's
    /// `BrowserUtilityPresentation.selected`.
    public static readonly UtilityLabel Selected = new(name: "selected", text: "Selected");

    /// The state of the fan's other destinations, as the Mac's
    /// `BrowserUtilityPresentation.notSelected`.
    public static readonly UtilityLabel NotSelected = new(name: "notSelected", text: "Not selected");

    public static IReadOnlyList<UtilityLabel> All { get; } = [
        NoResults,
        NoFilteredItems,
        ClearSearch,
        RestoreTab,
        OpenHistoryEntry,
        HistoryVisits,
        Paused,
        TransferRate,
        TimeRemaining,
        TransferRateAndTimeRemaining,
        BytesDownloaded,
        BytesOfTotal,
        TransferRateSpoken,
        DownloadsCount,
        NewDownloadsCount,
        CommonListsTooltip,
        Expanded,
        Collapsed,
        Selected,
        NotSelected
    ];

    #endregion

    #region Variables

    public string Name { get; }

    /// The English words, which are also their catalog key.
    [Localized(AllowsFormat = true)]
    public string Text { get; }

    #endregion

    #region Constructors

    private UtilityLabel(string name, string text) {
        Name = name;
        Text = text;
    }

    #endregion

    #region Actions - Lookup

    public static UtilityLabel? Named(string? name) => All.FirstOrDefault(label => label.Name == name);

    #endregion
}

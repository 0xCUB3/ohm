namespace OhmKernel.Contracts;

/// A sample document a Getting Started practice tab displays in the practice
/// window's document area, as `BrowserGettingStartedPracticeWindow.practiceDocument`
/// renders it: its illustration symbol, heading, body text or checklist items,
/// and whether it shows the rearrange instructions when inside a Split View.
/// A document travels as its index in `All`, so `All` is append-only.
public sealed class PracticeDocument {
    #region Static Variables

    /// The trail guide sample document shown by the trail tab and other non-packing tabs.
    public static readonly PracticeDocument Trail = new(
        name: "trail",
        symbol: "mountain.2",
        heading: "Weekend trail guide",
        detail: "Distance: 4.2 miles\nDuration: 2 hours\nRoute: lakeside loop",
        itemSymbol: null,
        items: [],
        showsSplitRearrange: false);

    /// The packing checklist sample document shown by `PracticeTab.Packing`.
    public static readonly PracticeDocument Packing = new(
        name: "packing",
        symbol: null,
        heading: "Packing list",
        detail: null,
        itemSymbol: "checkmark.circle",
        items: [GuideLabel.WalkingShoes, GuideLabel.WaterBottle, GuideLabel.TrailMap],
        showsSplitRearrange: true);

    /// Every practice sample document, in append-only order.
    public static IReadOnlyList<PracticeDocument> All { get; } = [Trail, Packing];

    #endregion

    #region Variables

    /// The document's stable spelling, used for lookup.
    public string Name { get; }

    /// The SF Symbol drawn above the heading, or null when the document draws none.
    public string? Symbol { get; }

    /// The document's display heading.
    [Localized]
    public string Heading { get; }

    /// Multi-line descriptive text under the heading, or null for a checklist document.
    [Localized]
    public string? Detail { get; }

    /// The SF Symbol drawn beside each checklist item, or null when the document holds no items.
    public string? ItemSymbol { get; }

    /// The checklist items shown under the heading, in display order.
    public IReadOnlyList<GuideLabel> Items { get; }

    /// Whether this document's card shows the Split View rearrange controls when two cards are side by side.
    public bool ShowsSplitRearrange { get; }

    #endregion

    #region Constructors

    private PracticeDocument(string name, string? symbol, string heading, string? detail, string? itemSymbol,
        IReadOnlyList<GuideLabel> items, bool showsSplitRearrange) {
        Name = name;
        Symbol = symbol;
        Heading = heading;
        Detail = detail;
        ItemSymbol = itemSymbol;
        Items = items;
        ShowsSplitRearrange = showsSplitRearrange;
    }

    #endregion

    #region Actions - Lookup

    /// The document with spelling `name`, or null when none matches.
    public static PracticeDocument? Named(string? name) => All.FirstOrDefault(document => document.Name == name);

    #endregion
}

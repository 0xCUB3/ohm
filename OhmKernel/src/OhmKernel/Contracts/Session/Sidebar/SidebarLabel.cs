namespace OhmKernel.Contracts;

/// The fixed words the sidebar and the Split View columns beside it show and
/// speak, apart from what their own fixed sets and menus name. Each member's
/// `Text` is the Mac's String Catalog key for the same words where the Mac
/// shows them, `%lld` standing for a count, so both platforms read one
/// translation. A label travels as its index in `All`, so `All` is
/// append-only.
public sealed class SidebarLabel {
    #region Static Variables

    /// What the address field shows while it holds no address, as
    /// `BrowserAddressContent` prompts.
    public static readonly SidebarLabel AddressPrompt = new(name: "addressPrompt", text: "Search or enter website");

    /// The open tabs' divider button that clears the other tabs, as
    /// `BrowserCurrentTabsDivider` names it.
    public static readonly SidebarLabel Clear = new(name: "clear", text: "Clear");

    /// The same button while it clears every open tab.
    public static readonly SidebarLabel ClearAll = new(name: "clearAll", text: "Clear All");

    /// What assistive technologies call the button while it clears the other
    /// tabs.
    public static readonly SidebarLabel ClearOthersTitle = new(name: "clearOthersTitle", text: "Clear Other Tabs");

    /// What assistive technologies call the button while it clears every open
    /// tab.
    public static readonly SidebarLabel ClearAllTitle = new(name: "clearAllTitle", text: "Clear All Tabs");

    /// What the button does while it clears the other tabs, as assistive
    /// technologies describe it.
    public static readonly SidebarLabel ClearOthersDescription = new(name: "clearOthersDescription",
        text: "Moves the other open tabs to Archive");

    /// What the button does while it clears every open tab, as assistive
    /// technologies describe it.
    public static readonly SidebarLabel ClearAllDescription = new(name: "clearAllDescription", text: "Moves all open tabs to Archive");

    /// What assistive technologies call a divider between Split View columns,
    /// as `BrowserSplitCardResizeHandle` names it.
    public static readonly SidebarLabel ResizeColumns = new(name: "resizeColumns", text: "Resize Split View Columns");

    /// Which divider between Split View columns it is, counting from one, as
    /// `BrowserSplitCardResizeHandle` speaks it while it has no measurement.
    public static readonly SidebarLabel DividerPosition = new(name: "dividerPosition", text: "Divider %lld");

    /// What assistive technologies call the row of Space icons, as
    /// `BrowserSpacePager` names it.
    public static readonly SidebarLabel Spaces = new(name: "spaces", text: "Spaces");

    /// Every label, in the order their wire tags count.
    public static IReadOnlyList<SidebarLabel> All { get; } = [AddressPrompt, Clear, ClearAll, ClearOthersTitle, ClearAllTitle,
        ClearOthersDescription, ClearAllDescription, ResizeColumns, DividerPosition, Spaces];

    #endregion

    #region Variables

    /// The label's stored spelling, which names it at the wire boundary.
    public string Name { get; }

    /// The English words, which are also their catalog key.
    [Localized(AllowsFormat = true)]
    public string Text { get; }

    #endregion

    #region Constructors

    private SidebarLabel(string name, string text) {
        Name = name;
        Text = text;
    }

    #endregion

    #region Actions - Lookup

    /// The label `name` spells, or null for one this build does not know.
    public static SidebarLabel? Named(string? name) => All.FirstOrDefault(label => label.Name == name);

    #endregion
}

namespace OhmKernel.Contracts;

/// The localized words the Mac shows for this part of its extensions interface.
/// Members travel by index, so `All` is append-only.
public sealed class ExtensionActionLabel {
    #region Static Variables

    /// `ChromiumExtensionStore.swift:268`. Absent from the String Catalog.
    public static readonly ExtensionActionLabel NeedsPage = new(name: "needsPage",
        text: "This extension action needs an open page.");

    /// `BrowserSiteExtensionsSection.swift:49`. String Catalog key.
    public static readonly ExtensionActionLabel AllExtensions = new(name: "allExtensions",
        text: "All Extensions");

    /// Every label, in wire order.
    public static IReadOnlyList<ExtensionActionLabel> All { get; } = [NeedsPage, AllExtensions];

    #endregion

    #region Variables

    /// The label's stable name.
    public string Name { get; }

    /// The Mac's English text and its String Catalog key.
    [Localized]
    public string Text { get; }

    #endregion

    #region Constructors

    private ExtensionActionLabel(string name, string text) {
        Name = name;
        Text = text;
    }

    #endregion

    #region Actions - Lookup

    /// The label whose stable name matches `name`, if there is one.
    public static ExtensionActionLabel? Named(string? name) => All.FirstOrDefault(label => label.Name == name);

    #endregion
}

namespace OhmKernel.Contracts;

/// The file actions in Advanced settings, in the order the section presents them.
public sealed class PortabilityAction {
    #region Static Variables

    public static readonly PortabilityAction ExportBrowserData = new("exportBrowserData", "Export Browser Data…",
        "Ohm Browser Data", "json", ExportFormat.BrowserData, "The browser-data file couldn’t be written.");
    public static readonly PortabilityAction ImportBrowserData = new("importBrowserData", "Import Browser Data…",
        "Ohm Browser Data", "json", exportFormat: null, "Ohm could not import this browser-data file.", "Reading browser data…");
    public static readonly PortabilityAction ExportBookmarks = new("exportBookmarks", "Export Bookmarks as HTML…",
        "HTML Bookmarks", "html", ExportFormat.Bookmarks, "The bookmarks file couldn’t be written.");

    public static IReadOnlyList<PortabilityAction> All { get; } =
        [ExportBrowserData, ImportBrowserData, ExportBookmarks];

    #endregion

    #region Variables

    public string Name { get; }

    [Localized]
    public string Title { get; }

    [Localized]
    public string FileDescription { get; }

    public string FileExtension { get; }
    public ExportFormat? ExportFormat { get; }

    [Localized]
    public string FailureMessage { get; }

    [Localized]
    public string ProgressMessage { get; }

    #endregion

    #region Constructors

    private PortabilityAction(string name, string title, string fileDescription, string fileExtension, ExportFormat? exportFormat,
        string failureMessage, string? progressMessage = null) {
        Name = name;
        Title = title;
        FileDescription = fileDescription;
        FileExtension = fileExtension;
        ExportFormat = exportFormat;
        FailureMessage = failureMessage;
        ProgressMessage = exportFormat?.PreparingMessage ?? progressMessage ?? "";
    }

    #endregion

    #region Actions - Lookup

    public static PortabilityAction? Named(string? name) => All.FirstOrDefault(action => action.Name == name);

    #endregion
}

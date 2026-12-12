namespace OhmKernel.Contracts;

/// A CSS viewport choice in the order BrowserDeveloperViewportMenu shows it.
public sealed class DeveloperViewportPreset {
    #region Static Variables

    public static readonly DeveloperViewportPreset Normal = new("normal", "Normal — Preview Off", "rectangle", null);
    public static readonly DeveloperViewportPreset CompactPhone = new("compactPhone", "Compact Phone", "iphone", new(375, 667));
    public static readonly DeveloperViewportPreset Phone = new("phone", "Phone", "iphone", new(390, 844));
    public static readonly DeveloperViewportPreset LargePhone = new("largePhone", "Large Phone", "iphone", new(430, 932));
    public static readonly DeveloperViewportPreset Desktop = new("desktop", "Desktop", "laptopcomputer", new(1280, 800));
    public static readonly DeveloperViewportPreset WideDesktop = new("wideDesktop", "Wide Desktop", "display", new(1920, 1080));
    public static readonly DeveloperViewportPreset Ultrawide = new("ultrawide", "Ultrawide", "display", new(2560, 1080));
    public static readonly DeveloperViewportPreset Custom = new("custom", "Custom", "ruler", null, editsSize: true);

    public static IReadOnlyList<DeveloperViewportPreset> All { get; } =
        [Normal, CompactPhone, Phone, LargePhone, Desktop, WideDesktop, Ultrawide, Custom];

    #endregion

    #region Variables

    public string Name { get; }
    [Localized]
    public string Title { get; }
    public string Symbol { get; }
    public DeveloperViewportSize? Size { get; }
    public bool EditsSize { get; }

    #endregion

    #region Constructors

    private DeveloperViewportPreset(string name, string title, string symbol, DeveloperViewportSize? size,
        bool editsSize = false) {
        Name = name;
        Title = title;
        Symbol = symbol;
        Size = size;
        EditsSize = editsSize;
    }

    #endregion
}

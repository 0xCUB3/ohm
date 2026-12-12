namespace OhmKernel.Contracts;

/// A full-page developer capture in the order BrowserDeveloperCaptureOptions presents it.
public sealed class DeveloperCaptureAction {
    #region Static Variables

    public static readonly DeveloperCaptureAction Portrait = new("portrait", "Capture in Portrait Mode",
        "rectangle.portrait.on.rectangle.portrait", needsImageClipboard: false, pageId => new SavePortraitCapture(pageId, 720));

    public static readonly DeveloperCaptureAction Copy = new("copy", "Copy Full Page Capture", "doc.on.clipboard",
        needsImageClipboard: true, pageId => new CopyFullPageCapture(pageId));

    public static IReadOnlyList<DeveloperCaptureAction> All { get; } = [Portrait, Copy];

    #endregion

    #region Variables

    public string Name { get; }

    [Localized]
    public string Title { get; }

    public string Symbol { get; }

    private readonly bool needsImageClipboard;
    private readonly Func<Guid, PlatformAction> request;

    #endregion

    #region Constructors

    private DeveloperCaptureAction(string name, string title, string symbol, bool needsImageClipboard,
        Func<Guid, PlatformAction> request) {
        Name = name;
        Title = title;
        Symbol = symbol;
        this.needsImageClipboard = needsImageClipboard;
        this.request = request;
    }

    #endregion

    #region Actions - Capture

    internal bool IsOffered(bool offersImageClipboard) => !needsImageClipboard || offersImageClipboard;

    internal MenuActionRow Row(bool isEnabled) =>
        new(new MenuLiteralTitle(Title), new SymbolMenuIcon(Symbol), new DeveloperCaptureChoice(this), isEnabled);

    internal PlatformAction RequestFor(Guid pageId) => request(pageId);

    #endregion
}

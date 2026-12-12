namespace OhmKernel.Contracts;

/// How a platform lets Ohm ask to become the default browser, with the
/// button General settings offers for it, as the Mac's
/// `BrowserDefaultBrowserRequestStyle` names each way. Each platform performs
/// every member through its visitor, so a way added here fails to compile
/// until each platform can take it. A request travels as its index in `All`,
/// so `All` is append-only.
[HasVisitor]
public sealed class DefaultBrowserRequest {
    #region Static Variables

    /// The system asks the person itself, as the Mac does.
    public static readonly DefaultBrowserRequest Direct = new(name: "direct", title: "Make Default",
        accessibilityIdentifier: "make-default-browser");

    /// The person chooses in the system's own settings, which Ohm opens.
    public static readonly DefaultBrowserRequest SystemSettings = new(name: "systemSettings", title: "Open Settings…",
        accessibilityIdentifier: "open-default-apps-settings");

    public static IReadOnlyList<DefaultBrowserRequest> All { get; } = [Direct, SystemSettings];

    #endregion

    #region Variables

    public string Name { get; }

    /// The button's words.
    [Localized]
    public string Title { get; }

    /// The button's handle for tests, as the Mac's button ships with it.
    public string AccessibilityIdentifier { get; }

    #endregion

    #region Constructors

    private DefaultBrowserRequest(string name, string title, string accessibilityIdentifier) {
        Name = name;
        Title = title;
        AccessibilityIdentifier = accessibilityIdentifier;
    }

    #endregion

    #region Actions - Lookup

    public static DefaultBrowserRequest? Named(string? name) => All.FirstOrDefault(request => request.Name == name);

    #endregion
}

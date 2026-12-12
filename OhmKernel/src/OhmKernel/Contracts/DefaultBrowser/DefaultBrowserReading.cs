namespace OhmKernel.Contracts;

/// What the system says about whether Ohm opens links, with how General
/// settings shows it, as the Mac's `BrowserDefaultBrowserStatus` does. Each
/// member's `Name` is the spelling Windows' shell reports its answer by
/// (`ShellTransport.defaultBrowser`), so the answer decodes once where the
/// shell gives it. A reading travels as its index in `All`, so `All` is
/// append-only.
public sealed class DefaultBrowserReading {
    #region Static Variables

    /// No check has answered yet.
    public static readonly DefaultBrowserReading Unchecked = new(name: "unchecked", title: "Not checked",
        symbol: "circle.dotted", tone: null, detail: null, offersRequest: true);

    /// Ohm opens links.
    public static readonly DefaultBrowserReading IsDefault = new(name: "isDefault", title: "Ohm",
        symbol: "checkmark.circle.fill", tone: StatusTone.Success, detail: null, offersRequest: false);

    /// Another app opens links.
    public static readonly DefaultBrowserReading AnotherBrowser = new(name: "notDefault", title: "Another browser",
        symbol: "circle", tone: null, detail: null, offersRequest: true);

    /// The system lists no Ohm to choose, because no installer registered
    /// it, so its settings cannot make Ohm the default.
    public static readonly DefaultBrowserReading Unregistered = new(name: "unregistered", title: "Unavailable",
        symbol: "exclamationmark.circle", tone: StatusTone.Warning,
        detail: "Install Ohm to make it your default browser.", offersRequest: false);

    /// The system was asked and could not say.
    public static readonly DefaultBrowserReading Indeterminate = new(name: "unknown", title: "Unavailable",
        symbol: "exclamationmark.circle", tone: StatusTone.Warning,
        detail: "The system could not determine the default browser.", offersRequest: true);

    /// The system could not be asked at all, where no shell answers.
    public static readonly DefaultBrowserReading Unavailable = new(name: "unavailable", title: "Unavailable",
        symbol: "exclamationmark.circle", tone: StatusTone.Warning,
        detail: "The system could not determine the default browser.", offersRequest: false);

    public static IReadOnlyList<DefaultBrowserReading> All { get; } = [
        Unchecked, IsDefault, AnotherBrowser, Unregistered, Indeterminate, Unavailable,
    ];

    #endregion

    #region Variables

    public string Name { get; }

    /// The status's words beside the row's title.
    [Localized]
    public string Title { get; }

    /// The SF Symbol beside the status.
    public string Symbol { get; }

    /// How the status reads, or null for the row's quiet style.
    public StatusTone? Tone { get; }

    /// Why the system could not say, under the group, or null where there is nothing to explain.
    [Localized]
    public string? Detail { get; }

    /// Whether the platform's way to make Ohm the default helps from here.
    internal bool OffersRequest { get; }

    #endregion

    #region Constructors

    private DefaultBrowserReading(string name, string title, string symbol, StatusTone? tone, string? detail,
        bool offersRequest) {
        Name = name;
        Title = title;
        Symbol = symbol;
        Tone = tone;
        Detail = detail;
        OffersRequest = offersRequest;
    }

    #endregion

    #region Actions - Lookup

    /// The reading the shell reports as `name`, or null for a spelling no reading has.
    public static DefaultBrowserReading? Named(string? name) => All.FirstOrDefault(reading => reading.Name == name);

    #endregion

    #region Actions - Requests

    /// The way `platform` offers to make Ohm the default while the system
    /// reads this way, or null where none would help.
    internal DefaultBrowserRequest? RequestOn(DevicePlatform platform) => OffersRequest ? platform.DefaultBrowserRequest : null;

    #endregion
}

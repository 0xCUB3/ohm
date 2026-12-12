namespace OhmKernel.Contracts;

/// Where an installed Ohm's update stands, from nothing under way through
/// the installed build, as the Mac's `BrowserSoftwareUpdatePhase` names each
/// step, with what the software update settings show for it and the commands
/// they offer. A platform's updater reports the step it is in and the
/// settings draw it from these members alone. A step travels as its index in
/// `All`, so `All` is append-only.
public sealed class UpdateStep {
    #region Static Variables

    /// Nothing is under way, so the settings show no step, only their own Check for Updates….
    public static readonly UpdateStep Idle = new(name: "idle", title: "Software Update", showsStatus: false,
        isWorking: false, isTransferring: false, offers: []);

    /// The updater asks whether to check by itself.
    public static readonly UpdateStep Permission = new(name: "permission", title: "Keep Ohm Up to Date",
        showsStatus: true, isWorking: false, isTransferring: false, offers: []);

    /// The feed is being read.
    public static readonly UpdateStep Checking = new(name: "checking", title: "Checking for Updates",
        showsStatus: true, isWorking: true, isTransferring: false, offers: [],
        widgetStatus: "Checking", widgetCanHide: true, widgetShowsMessage: false);

    /// The feed offers a newer build.
    public static readonly UpdateStep Available = new(name: "available", title: "Update Available",
        showsStatus: true, isWorking: false, isTransferring: false, offers: [UpdateCommand.Install],
        widgetStatus: "Ready to download", widgetCanHide: true, widgetUsesReleaseTitle: true,
        widgetAction: SidebarWidgetAction.DownloadUpdate);

    /// The offered build is downloading.
    public static readonly UpdateStep Downloading = new(name: "downloading", title: "Downloading Update",
        showsStatus: true, isWorking: true, isTransferring: true, offers: [],
        widgetStatus: "Downloading", widgetCanHide: true, widgetShowsMessage: false);

    /// The downloaded build is being prepared.
    public static readonly UpdateStep Extracting = new(name: "extracting", title: "Preparing Update",
        showsStatus: true, isWorking: true, isTransferring: true, offers: [],
        widgetStatus: "Preparing", widgetCanHide: true, widgetShowsMessage: false);

    /// The build is prepared and installs when Ohm relaunches.
    public static readonly UpdateStep ReadyToInstall = new(name: "readyToInstall", title: "Ready to Install",
        showsStatus: true, isWorking: false, isTransferring: false, offers: [],
        widgetStatus: "Ready to install", widgetCanHide: true);

    /// The build is installing.
    public static readonly UpdateStep Installing = new(name: "installing", title: "Installing Update",
        showsStatus: true, isWorking: true, isTransferring: false, offers: [],
        widgetStatus: "Installing", widgetCanHide: true);

    /// The feed offers nothing newer.
    public static readonly UpdateStep UpToDate = new(name: "upToDate", title: "Ohm Is Up to Date",
        showsStatus: true, isWorking: false, isTransferring: false, offers: [UpdateCommand.Dismiss],
        widgetStatus: "Up to date", widgetAction: SidebarWidgetAction.DismissUpdate);

    /// The check or the install did not go through, for the reason the updater gives.
    public static readonly UpdateStep Failed = new(name: "failed", title: "Update Check Failed",
        showsStatus: true, isWorking: false, isTransferring: false, offers: [UpdateCommand.Dismiss],
        widgetStatus: "Update error", widgetAction: SidebarWidgetAction.DismissUpdate);

    /// The new build is installed.
    public static readonly UpdateStep Installed = new(name: "installed", title: "Update Installed",
        showsStatus: true, isWorking: false, isTransferring: false, offers: [UpdateCommand.Dismiss],
        widgetStatus: "Installed", widgetAction: SidebarWidgetAction.DismissUpdate);

    /// Updates cannot run in this build at all.
    public static readonly UpdateStep Unavailable = new(name: "unavailable", title: "Software Update Unavailable",
        showsStatus: true, isWorking: false, isTransferring: false, offers: []);

    /// Every step, in the order an update moves through them.
    public static IReadOnlyList<UpdateStep> All { get; } = [
        Idle, Permission, Checking, Available, Downloading, Extracting, ReadyToInstall, Installing, UpToDate, Failed,
        Installed, Unavailable,
    ];

    #endregion

    #region Variables

    public string Name { get; }

    /// What the settings call the step.
    [Localized]
    public string Title { get; }

    /// Whether the settings show the step, its title, detail and commands, as
    /// every step but Idle has; while nothing is under way they offer their
    /// own `UpdateCommand.Check` alone, as `BrowserSoftwareUpdateSettingsSection`
    /// does.
    public bool ShowsStatus { get; }

    /// Whether the settings show that work is under way.
    public bool IsWorking { get; }

    /// Whether bytes are moving, so a measured progress has something to measure.
    public bool IsTransferring { get; }

    /// The commands the settings offer in this step, in the order they show.
    public IReadOnlyList<UpdateCommand> Offers { get; }

    internal string? WidgetStatus { get; }
    internal bool WidgetCanHide { get; }
    internal bool WidgetShowsMessage { get; }
    internal bool WidgetUsesReleaseTitle { get; }
    internal SidebarWidgetAction? WidgetAction { get; }

    #endregion

    #region Constructors

    private UpdateStep(string name, string title, bool showsStatus, bool isWorking, bool isTransferring,
        IReadOnlyList<UpdateCommand> offers, string? widgetStatus = null, bool widgetCanHide = false,
        bool widgetShowsMessage = true, bool widgetUsesReleaseTitle = false, SidebarWidgetAction? widgetAction = null) {
        Name = name;
        Title = title;
        ShowsStatus = showsStatus;
        IsWorking = isWorking;
        IsTransferring = isTransferring;
        Offers = offers;
        WidgetStatus = widgetStatus;
        WidgetCanHide = widgetCanHide;
        WidgetShowsMessage = widgetShowsMessage;
        WidgetUsesReleaseTitle = widgetUsesReleaseTitle;
        WidgetAction = widgetAction;
    }

    #endregion

    #region Actions - Lookup

    public static UpdateStep? Named(string? name) => All.FirstOrDefault(step => step.Name == name);

    #endregion
}

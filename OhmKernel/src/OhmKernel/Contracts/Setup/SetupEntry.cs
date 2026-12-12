using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// How the person arrived at setup: where it opens, whether it starts manual
/// setup over, whether finishing opens the Getting Started guide, and whether
/// the welcome offers to leave without finishing. An entry
/// travels as its index in `All`, so `All` is append-only.
public sealed class SetupEntry {
    #region Static Variables

    /// The first launch on a device. Finishing opens the guide the first time.
    public static readonly SetupEntry FirstRun = new(name: "firstRun",
        startsManualSetupOver: false, opensGuide: completed => !completed,
        opening: _ => new SetupWelcomePlace(), leavable: _ => false);
    /// Importing from another browser, asked for from the app.
    public static readonly SetupEntry ImportBrowser = new(name: "importBrowser",
        startsManualSetupOver: false, opensGuide: _ => false,
        opening: walk => new SetupStepPlace(SetupWalkStep.Bring).Entering(walk), leavable: _ => true);
    /// Setting up Spaces by hand, asked for from the app.
    public static readonly SetupEntry ManualSetup = new(name: "manualSetup",
        startsManualSetupOver: false, opensGuide: _ => false,
        opening: _ => new SetupStepPlace(SetupWalkStep.Spaces), leavable: _ => true);
    /// Setup again from the start. Finishing always opens the guide.
    public static readonly SetupEntry Rerun = new(name: "rerun",
        startsManualSetupOver: true, opensGuide: _ => true,
        opening: _ => new SetupWelcomePlace(), leavable: platform => platform.Setup.ShowsOverWindow);

    /// Every entry through which setup can open.
    public static IReadOnlyList<SetupEntry> All { get; } = [FirstRun, ImportBrowser, ManualSetup, Rerun];

    #endregion

    #region Variables

    /// The entry's stable spelling, used for lookup.
    public string Name { get; }

    /// Whether setup starts a manual setup over, where a device would
    /// otherwise go on with the one it kept.
    public bool StartsManualSetupOver { get; }

    private readonly Func<bool, bool> opensGuide;
    private readonly Func<SetupWalkContext, SetupPlace> opening;
    private readonly Func<DevicePlatform, bool> leavable;

    #endregion

    #region Constructors

    private SetupEntry(string name, bool startsManualSetupOver, Func<bool, bool> opensGuide,
        Func<SetupWalkContext, SetupPlace> opening, Func<DevicePlatform, bool> leavable) {
        Name = name;
        StartsManualSetupOver = startsManualSetupOver;
        this.opensGuide = opensGuide;
        this.opening = opening;
        this.leavable = leavable;
    }

    #endregion

    #region Actions - Lookup

    /// The entry with spelling `name`, or null when none matches.
    public static SetupEntry? Named(string? name) => All.FirstOrDefault(entry => entry.Name == name);

    #endregion

    #region Actions - Walking

    /// Where setup opens for this entry in `walk`.
    internal SetupPlace Opening(SetupWalkContext walk) {
        ArgumentNullException.ThrowIfNull(walk);
        return opening(walk);
    }

    /// Whether the welcome offers to leave setup on `platform`.
    internal bool IsLeavable(DevicePlatform platform) {
        ArgumentNullException.ThrowIfNull(platform);
        return leavable(platform);
    }

    #endregion

    #region Actions - Finishing

    /// Whether finishing opens the Getting Started guide on a device that
    /// has, or has not, `completed` setup before.
    public bool OpensGuide(bool completed) => opensGuide(completed);

    #endregion
}

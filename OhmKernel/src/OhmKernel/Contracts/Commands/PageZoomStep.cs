using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// A page zoom adjustment: one step up, one step down, or back to the device's
/// default zoom. The same levels are offered by the platform settings.
/// `All` is append-only.
public sealed class PageZoomStep {
    #region Static Variables

    /// How far apart two zooms may be and still count as the same level.
    public const double Tolerance = 0.001;

    /// The zoom levels the zoom commands step through and Settings offers.
    public static readonly IReadOnlyList<double> Levels = [0.5, 0.67, 0.8, 0.9, 1.0, 1.1, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0];

    public static readonly PageZoomStep In = new(
        name: "in",
        appliesWhenUnchanged: false,
        nextFactor: (current, _) => NextUp(current));

    public static readonly PageZoomStep Out = new(
        name: "out",
        appliesWhenUnchanged: false,
        nextFactor: (current, _) => NextDown(current));

    public static readonly PageZoomStep Reset = new(
        name: "reset",
        appliesWhenUnchanged: true,
        nextFactor: (_, defaultZoom) => defaultZoom);

    public static IReadOnlyList<PageZoomStep> All { get; } = [In, Out, Reset];

    #endregion

    #region Variables

    private readonly Func<double, double, double> nextFactor;

    public string Name { get; }

    /// Whether the step still asks the host page to apply the result when the
    /// factor already matches, as Actual Size clears a view pinch scale.
    public bool AppliesWhenUnchanged { get; }

    #endregion

    #region Constructors

    private PageZoomStep(string name, bool appliesWhenUnchanged, Func<double, double, double> nextFactor) {
        Name = name;
        AppliesWhenUnchanged = appliesWhenUnchanged;
        this.nextFactor = nextFactor;
    }

    #endregion

    #region Actions - Lookup

    public static PageZoomStep? Named(string? name) => All.FirstOrDefault(step => step.Name == name);

    #endregion

    #region Actions - Stepping

    /// The zoom factor this step reaches from `current` with device default
    /// `defaultZoom`, or null when the step changes nothing and does not apply
    /// unchanged.
    public double? Target(double current, double defaultZoom) {
        double next = nextFactor(current, defaultZoom);
        if (!AppliesWhenUnchanged && Math.Abs(next - current) <= Tolerance) return null;
        return next;
    }

    /// The whole-number percentage shown in the zoom indicator for `factor`.
    public static int Percent(double factor) => (int)Math.Round(factor * 100.0, MidpointRounding.AwayFromZero);

    /// Steps the command page's zoom in `run`, persisting the host's zoom in
    /// the page's profile when it shows an HTTP(S) site and requesting
    /// `ApplyPageZoom` from the host page.
    internal void Apply(CommandExecution run) {
        if (run.CommandPage is not { HasDocument: true } page || !page.Supports(EngineCapability.Zoom)
            || !run.PageAllows(facts => !facts.HasDeveloperViewport)) {
            return;
        }
        double defaultZoom = run.App.Device.Pages.DefaultZoom;
        double current = page.CurrentZoom(run, defaultZoom);
        if (Target(current, defaultZoom) is not { } next) return;
        if (page.DocumentAddress is { } address && SiteZoomLedger.Host(address) is not null
            && SiteZoomLedger.Allows(next) && run.App.Pages.Shown(page.Page) is { } space
            && space.ProfileId == page.ProfileId) {
            run.CommitPage(new SetSiteZoom(page.Id, address, AppliesWhenUnchanged ? null : next));
        }
        run.Request(new ApplyPageZoom(page.Id, next, Percent(next)));
    }

    private static double NextUp(double current) {
        foreach (double level in Levels) {
            if (level > current + Tolerance) return level;
        }
        return Math.Max(current, Levels[^1]);
    }

    private static double NextDown(double current) {
        for (int index = Levels.Count - 1; index >= 0; index--) {
            if (Levels[index] < current - Tolerance) return Levels[index];
        }
        return Math.Min(current, Levels[0]);
    }

    #endregion
}

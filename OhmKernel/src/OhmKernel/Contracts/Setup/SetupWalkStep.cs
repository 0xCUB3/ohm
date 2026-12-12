using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// A step of Setup's walk: its title and symbol, what the welcome says when
/// the walk starts on it, when a walk takes it, and the Space its page edits. A walk takes the steps its
/// facts call for, in `All`'s order: Continue leads from each to the next one
/// taken, and from the last into Ohm. Each platform draws a step's page and
/// chip through its visitor, so a step added here fails to compile until
/// every platform draws it. A step travels as its index in `All`, so `All` is
/// append-only.
[HasVisitor]
public sealed class SetupWalkStep {
    #region Static Variables

    /// Bringing tabs from another browser: read here where the device reads
    /// other browsers, or brought from a Mac where iCloud carries them.
    public static readonly SetupWalkStep Bring = new(name: "bring", title: "Bring Tabs", symbol: "square.and.arrow.down.fill",
        greeting: "Bring your tabs over, then set up your Spaces.",
        taken: walk => walk.Platform.ImportsBrowsers || walk.Platform.SupportsCloudSync, edits: _ => null);

    /// The person's first Space, made here while no browser brings Spaces in.
    public static readonly SetupWalkStep YourSpace = new(name: "yourSpace", title: "Your Space", symbol: "square.fill",
        greeting: "Set up your Spaces, then make Ohm home.", taken: walk => !walk.BringsSpaces,
        edits: walk => walk.FirstSpaceId);

    /// Every Space setup leaves, each opening a page of its own.
    public static readonly SetupWalkStep Spaces = new(name: "spaces", title: "Spaces", symbol: "square.grid.2x2.fill",
        greeting: null, taken: _ => true, edits: _ => null);

    /// The choices made once before Ohm starts: the default browser, the
    /// search every Space follows, and ad blocking.
    public static readonly SetupWalkStep Home = new(name: "home", title: "Make It Home", symbol: "house.fill",
        greeting: null, taken: _ => true, edits: _ => null);

    /// Every step in the order a walk takes them.
    public static IReadOnlyList<SetupWalkStep> All { get; } = [Bring, YourSpace, Spaces, Home];

    #endregion

    #region Variables

    /// The step's stable spelling, used for lookup and platform identifiers.
    public string Name { get; }

    /// The step's name on its chip and at the head of its page.
    [Localized]
    public string Title { get; }

    /// The SF Symbol the step shows with.
    public string Symbol { get; }

    /// What the welcome says when the walk starts on this step, or null for
    /// a step no walk starts on.
    [Localized]
    public string? Greeting { get; }

    /// Whether a walk with these facts takes the step.
    private readonly Func<SetupWalkContext, bool> taken;
    /// The Space the step's page edits in a walk with these facts, or null.
    private readonly Func<SetupWalkContext, Guid?> edits;

    #endregion

    #region Constructors

    private SetupWalkStep(string name, string title, string symbol, string? greeting, Func<SetupWalkContext, bool> taken,
        Func<SetupWalkContext, Guid?> edits) {
        Name = name;
        Title = title;
        Symbol = symbol;
        Greeting = greeting;
        this.taken = taken;
        this.edits = edits;
    }

    #endregion

    #region Actions - Lookup

    /// The step with spelling `name`, or null when none matches.
    public static SetupWalkStep? Named(string? name) => All.FirstOrDefault(step => step.Name == name);

    #endregion

    #region Actions - Walking

    /// The steps a walk with `walk`'s facts takes, in order.
    internal static IReadOnlyList<SetupWalkStep> Taken(SetupWalkContext walk) {
        ArgumentNullException.ThrowIfNull(walk);
        return [.. All.Where(step => step.taken(walk))];
    }

    /// The Space this step's page edits in `walk`, or null.
    internal Guid? EditedSpace(SetupWalkContext walk) {
        ArgumentNullException.ThrowIfNull(walk);
        return edits(walk);
    }

    #endregion
}

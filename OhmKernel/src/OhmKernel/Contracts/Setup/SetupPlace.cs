using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Where the person stands in Setup's walk: the welcome, a step's own page, a
/// Space's page under Spaces, or the Spaces a chosen browser brings under
/// Bring Tabs. Each case says which step it belongs to, where Back and the
/// way on lead from it, and where it stands once the walk changes under it.
/// Each platform draws every case through its visitor, so a case added here
/// fails to compile until each platform draws it.
[ContractUnion(HasVisitor = true)]
public abstract record SetupPlace {
    #region Abstract Methods

    /// The step this place belongs to, or null for the welcome, which stands
    /// before every step.
    internal abstract SetupWalkStep? Within();

    /// Where the place stands in `walk`: its step's place in the walk, and how
    /// deep in that step it lies.
    internal abstract (int Step, int Depth) Position(SetupWalkContext walk);

    /// This place as `walk` stands now, or the place it gives way to.
    internal abstract SetupPlace Following(SetupWalkContext walk);

    /// Resolves an explicit request to open this place in the current walk.
    internal virtual SetupPlace Entering(SetupWalkContext walk) => Following(walk);

    /// The button on the leading side, or null where there is none.
    internal abstract SetupOfferedButton? Leading(SetupWalkContext walk);

    /// The way on.
    internal abstract SetupOfferedButton Forward(SetupWalkContext walk);

    /// The Space this place's page edits, or null.
    internal abstract Guid? EditedSpace(SetupWalkContext walk);

    #endregion

    #region Actions - Walking

    /// Whether arriving here from `from` goes back toward the welcome.
    internal bool ComesBackFrom(SetupPlace from, SetupWalkContext walk) {
        ArgumentNullException.ThrowIfNull(from);
        ArgumentNullException.ThrowIfNull(walk);
        return Position(walk).CompareTo(from.Position(walk)) < 0;
    }

    #endregion
}

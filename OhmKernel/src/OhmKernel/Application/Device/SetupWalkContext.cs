using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// What Setup's walk reads while the core works out where it leads: the
/// device's platform, how the person arrived, what setup is doing, the review
/// it holds, and the manual setup's Spaces. Made each time the core publishes
/// setup, as `SettingsPageContext` is for a Settings page; nothing here is
/// named for one step.
internal sealed class SetupWalkContext {
    #region Variables

    /// The device class this walk runs on.
    internal DevicePlatform Platform { get; }
    /// How the person arrived at setup.
    internal SetupEntry Entry { get; }
    /// What setup is doing right now.
    internal SetupPhase Phase { get; }

    /// The steps this walk takes, in order.
    internal IReadOnlyList<SetupWalkStep> Steps => steps;

    /// The step the walk starts on.
    internal SetupWalkStep Opening => steps[0];

    /// Whether the browser setup reviews brings a Space in.
    internal bool BringsSpaces => review?.HasIncludedSpaces == true;

    /// The manual setup's first Space, which Your Space makes.
    internal Guid? FirstSpaceId => draft?.Spaces.FirstOrDefault()?.SpaceId;

    /// Whether the welcome offers to leave setup without finishing.
    internal bool IsLeavable => Entry.IsLeavable(Platform);

    private readonly List<SetupWalkStep> steps;
    private readonly SetupImportReview? review;
    private readonly SetupDraft? draft;

    #endregion

    #region Constructors

    /// Builds a walk context from the device's current setup facts.
    internal SetupWalkContext(DevicePlatform platform, SetupEntry entry, SetupPhase phase, SetupImportReview? review, SetupDraft? draft) {
        Platform = platform;
        Entry = entry;
        Phase = phase;
        this.review = review;
        this.draft = draft;
        steps = [.. SetupWalkStep.Taken(this)];
    }

    #endregion

    #region Actions - Order

    /// Whether this walk takes `step`.
    internal bool Takes(SetupWalkStep step) => steps.Contains(step);

    /// The step's position in the full walk, even when this walk skips it.
    internal int PositionOf(SetupWalkStep step) => SetupWalkStep.All.TakeWhile(candidate => candidate != step).Count();

    /// The first taken step after `step`, or null if none follows it.
    internal SetupWalkStep? After(SetupWalkStep step) {
        int position = PositionOf(step);
        return steps.FirstOrDefault(taken => PositionOf(taken) > position);
    }

    /// The last taken step before `step`, or null if none precedes it.
    internal SetupWalkStep? Before(SetupWalkStep step) {
        int position = PositionOf(step);
        return steps.LastOrDefault(taken => PositionOf(taken) < position);
    }

    /// The first step taken at or after `step` in `All`'s order, or the last
    /// one taken.
    internal SetupWalkStep Nearest(SetupWalkStep step) {
        return Takes(step) ? step : After(step) ?? steps[^1];
    }

    #endregion

    #region Actions - Places

    /// Whether the manual setup holds a Space identified by `spaceId`.
    internal bool Holds(Guid spaceId) => draft?.Spaces.Any(space => space.SpaceId == spaceId) == true;

    /// Whether setup currently reviews included Spaces from `source`.
    internal bool Reviews(ImportSource source) => review is { HasIncludedSpaces: true } held && held.Source == source;

    #endregion

    #region Actions - Buttons

    /// `button` doing `move`, held while setup applies an import.
    internal SetupOfferedButton Offer(SetupButton button, SetupMove move) => new(button, !Phase.HoldsWalk, move);

    /// The move that shows `place`.
    internal SetupMove Showing(SetupPlace place) => new SetupGoMove(new ShowSetupPlace(place));

    /// Start Browsing from the last step, held while setup is busy, importing
    /// first the Spaces a browser brings.
    internal SetupOfferedButton Finishing() =>
        new(SetupButton.StartBrowsing, !Phase.IsBusy, new SetupFinishMove(ImportsFirst: BringsSpaces));

    #endregion

    #region Actions - Walk

    /// The walk from the open `place`, even if its step has left the walk.
    internal SetupWalk Walk(SetupPlace place) {
        ArgumentNullException.ThrowIfNull(place);
        int reached = place.Within() is { } at ? steps.IndexOf(at) : -1;
        return new SetupWalk(
            [.. steps.Select((step, index) => new SetupWalkChip(step, index == reached, index <= reached,
                new ShowSetupPlace(new SetupStepPlace(step))))],
            Opening, place.Leading(this), place.Forward(this), place.EditedSpace(this));
    }

    #endregion
}

using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Opens the same document in a Quick Window owned by another Space of its own workspace.
public sealed record SiteControlSpaceChoice(SiteControlTarget Target, Guid SpaceId) : MenuChoice {
    #region Actions - Choosing

    internal override void Perform(MenuTurn turn) {
        if (turn.WindowId != Target.WindowId || new SiteControlSpaceMenu(Target).Subject(turn.App) is not { } subject
            || !subject.OtherSpaces.Any(group => group.Any(space => space.Id == SpaceId))) return;
        turn.Request(new OpenQuickWindow(SpaceId, subject.Link));
    }

    #endregion
}

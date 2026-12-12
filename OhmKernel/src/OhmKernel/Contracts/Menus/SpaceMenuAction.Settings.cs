using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The rows a Space's row and page in Settings, and its ohm in a group's
/// row, offer: renaming and restyling it, moving it in the workspace's order,
/// starting a Sub-Space or moving it into or out of a group, locking it, and
/// deleting it, as `BrowserSettingsSpaceMenu`, `BrowserSettingsSpacePage`,
/// `BrowserSpaceGroupMenuItems`, `BrowserSpaceDeletionMenuItems` and
/// `BrowserSpaceGroupOhmRow` offer them. A locked Space offers only what
/// does not need it unlocked.
public sealed partial class SpaceMenuAction {
    #region Static Variables

    /// Starts renaming the Space on its settings page.
    public static readonly SpaceMenuAction Rename = Requesting(name: "rename", MenuLabel.Rename, symbol: "pencil",
        scope => new BeginSpaceRename(scope.Space.Id), offers: scope => !scope.IsLocked);

    /// Opens the Space's settings on its appearance page.
    public static readonly SpaceMenuAction EditOhm = Requesting(name: "editOhm", MenuLabel.EditOhm, symbol: "paintpalette",
        scope => new OpenSpaceAppearance(scope.Space.Id), offers: scope => !scope.IsLocked);

    public static readonly SpaceMenuAction MoveUp = Reordering(name: "moveUp", MenuLabel.MoveUp, symbol: "arrow.up", step: -1,
        offers: _ => true);

    public static readonly SpaceMenuAction MoveDown = Reordering(name: "moveDown", MenuLabel.MoveDown, symbol: "arrow.down",
        step: 1, offers: _ => true);

    /// Moves a Sub-Space one place toward its group's primary, from its ohm.
    public static readonly SpaceMenuAction MoveLeft = Reordering(name: "moveLeft", MenuLabel.MoveLeft, symbol: "arrow.left",
        step: -1, offers: IsSubSpace);

    public static readonly SpaceMenuAction MoveRight = Reordering(name: "moveRight", MenuLabel.MoveRight, symbol: "arrow.right",
        step: 1, offers: IsSubSpace);

    /// Moves a Space one place to the left in the sidebar's Space switcher,
    /// moving a whole group for a primary or within the group for a Sub-Space.
    public static readonly SpaceMenuAction MovePickerLeft = Reordering(name: "movePickerLeft", MenuLabel.MoveLeft,
        symbol: "arrow.left", step: -1, offers: _ => true);

    /// Moves a Space one place to the right in the sidebar's Space switcher,
    /// moving a whole group for a primary or within the group for a Sub-Space.
    public static readonly SpaceMenuAction MovePickerRight = Reordering(name: "movePickerRight", MenuLabel.MoveRight,
        symbol: "arrow.right", step: 1, offers: _ => true);

    /// Starts a Sub-Space after this Space, sharing its sign-ins, and opens
    /// it on its settings page with its name ready to type, as Settings does.
    public static readonly SpaceMenuAction NewSubSpace = Committing(name: "newSubSpace", MenuLabel.NewSubSpace,
        symbol: "plus.square.on.square",
        (scope, ids) => new AddSubSpace(scope.WorkspaceId, scope.WindowId ?? Guid.Empty, ids.Next(), scope.Space.Id),
        offers: scope => !scope.IsPrivate && scope.WindowId is not null, enables: scope => !scope.IsDeleting,
        then: (_, turn, committed) => Opening(turn, committed.SpaceId), announces: true);

    /// Asks the person to confirm taking a Sub-Space out of its group, named
    /// by the group's primary. The title is asked only of a row its menu
    /// holds, so the Space has a primary then.
    public static readonly SpaceMenuAction SeparateFromPrimary = Requesting(name: "separateFromPrimary",
        MenuLabel.SeparateFromSpace, symbol: "rectangle.portrait.and.arrow.right",
        scope => scope.Session.GroupOf(scope.Space.Id)?.SeparationQuestion(scope.WorkspaceId, scope.Space),
        offers: IsSubSpace, enables: scope => scope.Allows(new SeparateSpace(scope.WorkspaceId, scope.Space.Id)),
        title: scope =>
            MenuLabel.SeparateFromSpace.WithName(scope.Session.Space(scope.Space.PrimaryId!.Value)?.Settings.Name ?? ""));

    /// Protects the Space and its group. Hosts that verify before protecting
    /// it receive the change to send once the device owner authenticates.
    public static readonly SpaceMenuAction TurnLockOn = new(name: "turnLockOn", MenuLabel.LockSpace, symbol: "lock",
        offers: scope => scope.Workspace.Kind.LocksSpaces && !scope.Space.Settings.RequiresAuthentication,
        allows: scope => scope.Allows(ProtectionIntent(scope)),
        perform: Protect, announces: true);

    /// Lets the Space open freely again, once the device owner authenticates:
    /// the platform runs the unlock exchange (`BeginUnlockingSpace`,
    /// `FinishUnlockingSpace`) and then sends the intent the action carries.
    public static readonly SpaceMenuAction TurnLockOff = Requesting(name: "turnLockOff", MenuLabel.LockSpace, symbol: "lock",
        scope => scope.Space.LockRemoval(scope.WorkspaceId),
        offers: scope => scope.Workspace.Kind.LocksSpaces && scope.Space.Settings.RequiresAuthentication);

    /// Asks the person to confirm deleting the Space, while another stays.
    public static readonly SpaceMenuAction Delete = Requesting(name: "delete", MenuLabel.DeleteSpace, symbol: "trash",
        (scope, turn) => scope.Session.GroupOf(scope.Space.Id)?.DeletionQuestion(scope.WorkspaceId,
            scope.WindowId ?? Guid.Empty, scope.Space, turn.App.Ids.Next()),
        offers: _ => true,
        enables: scope => scope.Session.StayingSpaces.Count > 1 && !scope.IsDeleting
            && scope.Allows(new BeginDeletingSpace(scope.WorkspaceId, scope.WindowId ?? Guid.Empty, scope.Space.Id,
                MenuSpace.CheckIds.Next())),
        title: scope => MenuLabel.DeleteSpace.WithName(scope.Space.Settings.Name), isDestructive: true);

    /// Asks the person to confirm deleting a primary with its Sub-Spaces,
    /// while a Space outside its group stays.
    public static readonly SpaceMenuAction DeleteWithSubSpaces = Requesting(name: "deleteWithSubSpaces",
        MenuLabel.DeleteSpaceAndSubSpaces, symbol: "trash",
        (scope, _) => scope.Session.GroupOf(scope.Space.Id)?.GroupDeletionQuestion(scope.WorkspaceId,
            scope.WindowId ?? Guid.Empty),
        offers: scope => scope.Session.Leads(scope.Space.Id),
        enables: scope => !scope.IsDeleting
            && scope.Allows(new BeginDeletingSpaceGroup(scope.WorkspaceId, scope.WindowId ?? Guid.Empty, scope.Space.Id)),
        title: scope => MenuLabel.DeleteSpaceAndSubSpaces.WithName(scope.Space.Settings.Name), isDestructive: true);

    /// Puts the Space back in the look of the house or scheme it started
    /// from, once it differs. The intent is made only once `enables` holds,
    /// so the Space has a starting look then.
    public static readonly SpaceMenuAction ResetAppearance = Committing(name: "resetAppearance", MenuLabel.ResetAppearance,
        symbol: "arrow.counterclockwise",
        (scope, _) => new SetSpaceBranding(scope.WorkspaceId, scope.Space.Id, scope.Space.Settings.Look.StartingLook()!),
        offers: scope => !scope.IsLocked,
        enables: scope => scope.Space.Settings.Look.StartingLook() is { } starting && starting != scope.Space.Settings.Look);

    public static readonly SpaceMenuAction ArtworkCredits = Requesting(name: "artworkCredits", MenuLabel.ArtworkCredits,
        symbol: "info.circle", _ => new ShowArtworkCredits(), offers: _ => true);

    #endregion

    #region Actions - Protection

    private static SetSpaceAccess ProtectionIntent(MenuSpace scope) =>
        new(scope.WorkspaceId, scope.Space.Id, SpaceAccessPolicy.DeviceOwnerAuthentication);

    private static void Protect(MenuSpace scope, MenuTurn turn) {
        var intent = ProtectionIntent(scope);
        if (scope.Platform.VerifiesSpaceProtection) {
            if (scope.Refusal(intent) is { } refusal) {
                turn.Announce(refusal);
                return;
            }
            var space = scope.Space;
            turn.Request(new VerifySpaceProtection(space.Id, space.ProfileId,
                SpaceQuestionLabel.ProtectReason.WithName(space.Settings.Name),
                SpaceQuestionLabel.LockChangeFailed.WithName(space.Settings.Name), intent));
            return;
        }
        if (turn.TryCommit(intent, announces: true)) turn.Commit(new LockSpace(scope.Space.Id));
    }

    #endregion

    #region Actions - Groups

    /// Whether the Space is a Sub-Space of another's group.
    private static bool IsSubSpace(MenuSpace scope) => scope.Space.PrimaryId is not null;

    #endregion
}

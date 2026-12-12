using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// What a split's menu acts on: the split the sidebar draws as one row in an
/// unlocked Space, as the window that asked shows it.
internal sealed class SplitGroupMenuSubject {
    #region Variables

    /// The Space that holds the split.
    internal MenuSpace Scope { get; }

    /// The split.
    internal Guid GroupId { get; }

    /// The split's tabs, in order.
    internal IReadOnlyList<Guid> Members { get; }

    /// The window that asked.
    internal Guid WindowId { get; }

    internal Guid WorkspaceId => Scope.WorkspaceId;

    internal Guid SpaceId => Scope.Space.Id;

    /// Whether the split sits among the open tabs, whose tabs close; a pinned
    /// or saved split's stay.
    internal bool IsOpen => Scope.Space.Tabs.FirstOrDefault(tab => tab.Id == Members[0]) is { Placement.IsDurable: false };

    /// The split's tabs as picks the intents that act on picks take.
    internal TabSelection Selection => new([.. Members], [], [.. Members]);

    #endregion

    #region Constructors

    private SplitGroupMenuSubject(MenuSpace scope, Guid groupId, IReadOnlyList<Guid> members, Guid windowId) {
        Scope = scope;
        GroupId = groupId;
        Members = members;
        WindowId = windowId;
    }

    #endregion

    #region Actions - Reading

    /// The split `groupId` of the unlocked Space `spaceId`, as the window
    /// `windowId` shows it, or null when the window or Space is gone, the
    /// Space is locked, or the sidebar draws no such split.
    internal static SplitGroupMenuSubject? Of(OhmApp app, Guid workspaceId, Guid? windowId, Guid spaceId, Guid groupId) {
        if (windowId is not { } window || MenuSpace.Unlocked(app, workspaceId, window, spaceId) is not { } scope) return null;
        var members = scope.Space.SplitMembers(groupId);
        return members.Count > 1 ? new(scope, groupId, members, window) : null;
    }

    #endregion
}

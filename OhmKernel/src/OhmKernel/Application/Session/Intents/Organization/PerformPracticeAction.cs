using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Performs `Action` on the Getting Started practice workspace `WorkspaceId`,
/// using `WindowId` as the issuing window for actions that update or read the
/// shown tab. Refused with `UnknownWorkspace` when the workspace is not a
/// practice workspace, `UnknownSpace` when its practice Space is missing,
/// `UnknownTab` when a required practice tab is gone, or the underlying edit's
/// refusal such as `NoCurrentTabs` or `AlreadyInSplit`.
public sealed record PerformPracticeAction(Guid WorkspaceId, Guid WindowId, PracticeAction Action)
    : SessionIntent(WorkspaceId) {
    #region Actions - Session

    /// Verifies that the target workspace is a practice workspace and delegates
    /// the edit to `Action`.
    internal override SessionEdit? Edit(NativeSessionAuthority workspace, SessionTurn turn) {
        ArgumentNullException.ThrowIfNull(Action);
        if (!workspace.Kind.IsPractice) throw new Rejected(new UnknownWorkspace(WorkspaceId));
        var space = turn.Basis.Spaces.FirstOrDefault() ?? throw new Rejected(new UnknownSpace(Guid.Empty));
        return Action.Perform(workspace, turn, WorkspaceId, WindowId, space);
    }

    #endregion
}

using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// What describing a waiting question reads: the prompt, who it belongs to,
/// the name of its Space, the address of the page that asked it as the page
/// showed it then, and the platform it is shown on.
internal sealed record PromptContext(Guid PromptId, PromptOwner Owner, string SpaceName, string? Address, DevicePlatform Platform) {
    #region Variables

    /// The name of the question's Space, as the person wrote it.
    public PromptText Space => new PromptLiteralText(SpaceName);

    #endregion

    #region Actions - Access

    /// The Space the prompt can describe, even when its page outlives the window.
    internal static SpaceState? AccessibleSpace(Device device, Guid workspaceId, Guid spaceId) =>
        device.Attached(workspaceId) is { } workspace && !workspace.IsDeleting(spaceId)
            && workspace.Current.ViewedSpace(spaceId) is { } space && !workspace.IsLocked(space)
            ? space : null;

    #endregion

    #region Actions - Moves

    /// Sends `answer` from the question's window, which the core refuses from
    /// any other.
    public PromptMove Answering(PromptIntent answer) => new PromptCommitMove(new AnswerWindowPrompt(Owner.WindowId, answer));

    #endregion
}

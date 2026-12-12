namespace OhmKernel.Contracts;

/// The file a download the engine asked about goes to, or none to cancel it.
/// Choosing where a file goes never overrides the engine's safety verdict. It
/// describes itself without the path.
public sealed record SettleDownloadDestination(Guid PromptId, [property: Sensitive] string? Path) : EngineCommand {
    #region Actions - Description

    /// The command without its path.
    public override string ToString() => $"SettleDownloadDestination {{ PromptId = {PromptId}, Path = <redacted> }}";

    #endregion
}

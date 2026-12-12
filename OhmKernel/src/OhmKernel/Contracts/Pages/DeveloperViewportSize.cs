namespace OhmKernel.Contracts;

/// The width and height of a developer preview in CSS pixels.
public sealed record DeveloperViewportSize(int Width, int Height) {
    #region Static Variables

    /// The largest dimension accepted by BrowserDeveloperCustomViewportFields.
    public const int Maximum = 8192;

    #endregion

    #region Variables

    internal bool IsValid => Width is >= 1 and <= Maximum && Height is >= 1 and <= Maximum;

    #endregion
}
